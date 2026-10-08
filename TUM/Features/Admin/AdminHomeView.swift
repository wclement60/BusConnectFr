import SwiftUI

// MARK: - Bouton header (comme TopNavBar.js : bouclier + « ADM »)

struct AdminHeaderButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 14, weight: .semibold))
                Text("ADM")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Administration")
    }
}

// MARK: - Panneau admin

private enum AdminPinGatePhase {
    case checking
    case setup
    case input
    case ready
}

struct AdminHomeView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared
    @State private var path: [AdminDestination] = []
    @State private var showMenu = false
    @State private var pinPhase: AdminPinGatePhase = .checking

    private var adminBiometricAvailable: Bool {
        guard let userId = auth.currentUser?.id else { return false }
        return BiometricAuthService.isAvailable
            && BiometricAuthService.hasAdminBiometricUnlock(userId: userId)
    }

    var body: some View {
        pinGateContent
            .task(id: auth.currentUser?.id) {
                await evaluatePinGate()
            }
            .onDisappear {
                AdminPinService.clearVerification()
            }
    }

    @ViewBuilder
    private var pinGateContent: some View {
        switch pinPhase {
        case .checking:
            ProgressView("Vérification…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .setup:
            AdminPinSetupView(
                onComplete: { pin in await handlePinSetup(pin) },
                onCancel: closeAdmin
            )
        case .input:
            AdminPinInputView(
                title: "Accès Administration",
                subtitle: "Entrez votre code PIN à 4 chiffres",
                showsBiometric: adminBiometricAvailable,
                onComplete: { pin in await handlePinVerify(pin) },
                onCancel: closeAdmin,
                onBiometric: { await handleBiometricUnlock() }
            )
        case .ready:
            adminNavigationStack
                .task {
                    if let userId = auth.currentUser?.id {
                        await admin.load(userId: userId, modtools: auth.profile?.modtools)
                    }
                }
        }
    }

    private var adminNavigationStack: some View {
        NavigationStack(path: $path) {
            Group {
                if admin.hasAdminAccess {
                    adminContent
                } else {
                    accessDeniedView
                }
            }
            .navigationTitle(path.isEmpty ? "Tableau de bord" : (path.last?.title ?? "Administration"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: closeAdmin) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.title3)
                    }
                }
                if admin.hasAdminAccess {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showMenu = true } label: {
                            Image(systemName: "line.3.horizontal")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel("Menu administration")
                    }
                }
            }
            .sheet(isPresented: $showMenu) {
                AdminMenuSheetView(
                    onSelect: { destination in
                        showMenu = false
                        guard AdminPermissionsStore.shared.hasPermission(destination.permission) else { return }
                        if destination == .dashboard {
                            path.removeAll()
                        } else {
                            path = [destination]
                        }
                    },
                    onClose: { showMenu = false }
                )
            }
            .navigationDestination(for: AdminDestination.self) { destination in
                AdminPermissionGate(destination: destination) {
                    adminDestinationView(destination)
                }
            }
            .onAppear {
                NativeAppTrackingStore.shared.setScreen(NativeAppScreen.admin.path)
                openPendingAdminTicketIfNeeded()
            }
            .onChange(of: path) { destinations in
                let screen = destinations.last.map { NativeAppScreen.adminPage($0) }
                    ?? NativeAppScreen.admin.path
                NativeAppTrackingStore.shared.setScreen(screen)
            }
        }
    }

    private func closeAdmin() {
        NotificationRouter.shared.pendingAdminTicket = nil
        AdminPinService.clearVerification()
        dismiss()
    }

    private func openPendingAdminTicketIfNeeded() {
        guard NotificationRouter.shared.pendingAdminTicket != nil,
              admin.hasPermission(AdminDestination.supportTickets.permission) else { return }
        path = [.supportTickets]
    }

    @MainActor
    private func evaluatePinGate() async {
        guard admin.hasAdminAccess, let userId = auth.currentUser?.id else {
            pinPhase = .ready
            return
        }

        if AdminPinService.isVerifiedInSession(userId: userId) {
            pinPhase = .ready
            return
        }

        pinPhase = .checking
        let userHasPin = await AdminPinService.hasPin(userId: userId)

        if userHasPin,
           BiometricAuthService.isAvailable,
           BiometricAuthService.hasAdminBiometricUnlock(userId: userId),
           await BiometricAuthService.tryAdminBiometricUnlock(userId: userId) {
            AdminPinService.markVerified(userId: userId)
            pinPhase = .ready
            return
        }

        pinPhase = userHasPin ? .input : .setup
    }

    private func handleBiometricUnlock() async -> Bool {
        guard let userId = auth.currentUser?.id else { return false }
        guard await BiometricAuthService.tryAdminBiometricUnlock(userId: userId) else { return false }
        AdminPinService.markVerified(userId: userId)
        await MainActor.run { pinPhase = .ready }
        return true
    }

    private func enrollAdminBiometricIfPossible(userId: String) {
        BiometricAuthService.enableAdminBiometricUnlock(userId: userId)
    }

    private func handlePinVerify(_ pin: String) async -> Bool {
        guard let userId = auth.currentUser?.id else { return false }
        let result = await AdminPinService.verifyPin(userId: userId, pin: pin)
        if result.isSuccess {
            enrollAdminBiometricIfPossible(userId: userId)
            await MainActor.run { pinPhase = .ready }
            return true
        }
        return false
    }

    private func handlePinSetup(_ pin: String) async -> AdminPinSetupOutcome {
        guard let userId = auth.currentUser?.id else {
            return .failure("Session invalide")
        }
        let result = await AdminPinService.setPin(userId: userId, pin: pin)
        if result.isSuccess {
            enrollAdminBiometricIfPossible(userId: userId)
            await MainActor.run { pinPhase = .ready }
            return .success
        }
        return .failure(result.errorMessage ?? "Erreur")
    }

    private var adminContent: some View {
        AdminDashboardView { destination in
            guard admin.hasPermission(destination.permission) else { return }
            path.append(destination)
        }
    }

    @ViewBuilder
    private func adminDestinationView(_ destination: AdminDestination) -> some View {
        if destination == .dashboard {
            AdminDashboardView { nested in
                guard admin.hasPermission(nested.permission) else { return }
                path.append(nested)
            }
            .navigationTitle("Tableau de bord")
        } else if destination == .supportTickets {
            AdminSupportTicketsView(
                initialTicketId: NotificationRouter.shared.pendingAdminTicket?.ticketId
            )
        } else if destination == .operators {
            AdminOperatorsView()
        } else if destination == .gtfsCalendar {
            AdminGtfsCalendarView()
        } else if destination == .userReports {
            AdminUserReportsView()
        } else if destination == .users {
            AdminMembersView()
        } else if destination == .infoImageGenerator {
            AdminInfoImageGeneratorView()
        } else if destination == .vehicles {
            AdminVehiclesView()
        } else if destination == .vehicleMonitoring {
            AdminVehicleMonitoringView()
        } else if destination == .linesManagement {
            AdminLinesManagementView()
        } else if destination == .gtfsAutoUpdate {
            AdminGtfsAutoUpdateView()
        } else if destination == .priorityAlerts {
            AdminPriorityAlertsView()
        } else if destination == .alertReseau {
            AdminNetworkBannerAlertsView()
        } else if destination == .infoModals {
            AdminInfoModalsView()
        } else if destination == .specialModals {
            AdminSpecialModalsView()
        } else if destination == .alertesConditionnelles {
            AdminConditionalAlertsView()
        } else if destination == .kidnappingAlerts {
            AdminKidnappingAlertsView()
        } else if destination == .mouvementSocial {
            AdminMouvementSocialView()
        } else if destination == .mouvementSocialEvents {
            AdminMouvementSocialEventsView()
        } else if destination == .tripCancellation {
            AdminTripCancellationView()
        } else if destination == .stopSuppressions {
            AdminStopSuppressionView()
        } else if destination == .exceptionalTerminus {
            AdminExceptionalTerminusView()
        } else if destination == .exceptionalDeparture {
            AdminExceptionalDepartureView()
        } else if destination == .specialSchedule {
            AdminSpecialScheduleView()
        } else if destination == .stopCities {
            AdminStopCitiesView()
        } else if destination == .survey {
            AdminSurveyView()
        } else if destination == .onlineUsers {
            AdminOnlineUsersView()
        } else if destination == .permissions {
            AdminPermissionsView()
        } else {
            AdminPlaceholderView(destination: destination)
        }
    }

    private var accessDeniedView: some View {
        VStack(spacing: 20) {
            EmptyStateView(
                icon: "lock.shield",
                title: "Accès refusé",
                subtitle: "Vous n'avez pas les droits nécessaires pour accéder à l'administration."
            )
            Button("Fermer", action: closeAdmin)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

// MARK: - Protection par permission (ProtectedAdminRoute)

struct AdminPermissionGate<Content: View>: View {
    @ObservedObject private var admin = AdminPermissionsStore.shared
    let destination: AdminDestination
    @ViewBuilder let content: () -> Content

    var body: some View {
        if admin.hasPermission(destination.permission) {
            content()
        } else {
            AdminPageAccessDeniedView(destination: destination)
        }
    }
}

struct AdminPageAccessDeniedView: View {
    let destination: AdminDestination

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.red)

                VStack(spacing: 8) {
                    Text("Accès refusé")
                        .font(.title2.bold())
                    Text("Vous n'avez pas les droits nécessaires pour accéder à « \(destination.title) ».")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let permission = destination.permission {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Permission requise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(AdminPermissionsFormatting.permissionLabel(permission))
                            .font(.subheadline.weight(.medium))
                        Text(permission)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(destination.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Menu latéral (feuille)

private struct AdminMenuSheetView: View {
    @ObservedObject private var admin = AdminPermissionsStore.shared
    let onSelect: (AdminDestination) -> Void
    let onClose: () -> Void

    private var visibleGroups: [AdminMenuGroup] {
        var result: [AdminMenuGroup] = [
            AdminMenuGroup(id: "home", title: "Général", items: [.dashboard])
        ]
        result.append(contentsOf: AdminMenuCatalog.menuGroups.compactMap { group in
            let items = group.items.filter { admin.hasPermission($0.permission) }
            guard !items.isEmpty else { return nil }
            return AdminMenuGroup(id: group.id, title: group.title, items: items)
        })
        return result
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(visibleGroups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(group.accentGradient)
                                    .frame(width: 4, height: 16)
                                Text(group.title.uppercased())
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(group.accentColor)
                                    .tracking(0.6)
                            }
                            .padding(.horizontal, 4)

                            VStack(spacing: 6) {
                                ForEach(group.items) { item in
                                    Button { onSelect(item) } label: {
                                        HStack(spacing: 14) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(item.dashboardGradient)
                                                    .frame(width: 44, height: 44)
                                                Image(systemName: item.icon)
                                                    .font(.system(size: 18, weight: .semibold))
                                                    .foregroundStyle(.white)
                                            }
                                            Text(item.title)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(group.accentColor.opacity(0.45))
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(alignment: .leading) {
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(group.accentColor.opacity(0.12), lineWidth: 1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer", action: onClose)
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Placeholder sous-pages

struct AdminPlaceholderView: View {
    let destination: AdminDestination

    var body: some View {
        VStack(spacing: 12) {
            EmptyStateView(
                icon: destination.icon,
                title: destination.title,
                subtitle: destination.description
            )
            Text("Étape suivante : porter l'écran web « \(destination.title) » vers l'app native.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .navigationTitle(destination.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
