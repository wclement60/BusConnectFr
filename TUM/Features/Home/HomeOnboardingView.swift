import SwiftUI
import CoreLocation
import UserNotifications
import UIKit

// MARK: - Persistence (une fois par appareil)

enum HomeOnboardingStore {
    private static let completedKey = "homeOnboardingCompleted"
    private static let legacySeenVersionKey = "homeOnboardingSeenVersion"

    static var shouldShow: Bool {
        migrateLegacyIfNeeded()
        return !UserDefaults.standard.bool(forKey: completedKey)
    }

    static func markCompleted() {
        UserDefaults.standard.set(true, forKey: completedKey)
    }

    static func resetForReplay() {
        UserDefaults.standard.removeObject(forKey: completedKey)
    }

    private static func migrateLegacyIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: completedKey) else { return }
        guard UserDefaults.standard.string(forKey: legacySeenVersionKey) != nil else { return }
        UserDefaults.standard.set(true, forKey: completedKey)
    }
}

extension Notification.Name {
    static let showHomeOnboarding = Notification.Name("com.tum.showHomeOnboarding")
}

// MARK: - Steps

private enum OnboardingStepId: Hashable {
    case welcome
    case location
    case notifications
    case privacy
}

private struct OnboardingFeature: Identifiable {
    let id: String
    let icon: String
    let label: String
}

// MARK: - Location helper

@MainActor
private final class OnboardingLocationHelper: NSObject, ObservableObject, CLLocationManagerDelegate {
    fileprivate let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLAuthorizationStatus, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var status: CLAuthorizationStatus { manager.authorizationStatus }

    var isGranted: Bool {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse: return true
        default: return false
        }
    }

    var isDetermined: Bool { status != .notDetermined }

    func requestPermission() async -> CLAuthorizationStatus {
        if isDetermined { return status }
        return await withCheckedContinuation { cont in
            continuation = cont
            manager.requestWhenInUseAuthorization()
        }
    }

    func requestLocationIfPossible() {
        guard isGranted else { return }
        manager.requestLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard let continuation else { return }
            let status = manager.authorizationStatus
            guard status != .notDetermined else { return }
            self.continuation = nil
            continuation.resume(returning: status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

// MARK: - Onboarding screen (style Bus Connect RN)

struct HomeOnboardingView: View {
    var onFinished: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    @State private var steps: [OnboardingStepId] = [.welcome]
    @State private var stepIndex = 0
    @State private var isResolving = true
    @State private var actionLoading = false
    @State private var contentOpacity: Double = 1
    @State private var contentOffset: CGFloat = 0
    @State private var showPrivacyPolicy = false

    @StateObject private var locationHelper = OnboardingLocationHelper()

    private static let accentBlue = Color(red: 0, green: 122 / 255, blue: 1) // #007AFF
    private static let primaryBlue = Color(red: 0, green: 81 / 255, blue: 168 / 255) // #0051A8
    private static let highlightYellow = Color(red: 1, green: 235 / 255, blue: 59 / 255) // #FFEB3B

    private var currentStep: OnboardingStepId { steps[stepIndex] }
    private var isLastStep: Bool { stepIndex >= steps.count - 1 }
    private var isTight: Bool { UIScreen.main.bounds.height < 700 }

    private var welcomeFeatures: [OnboardingFeature] {
        if let release = WhatsNewCatalog.releaseMatchingInstalledVersion() ?? WhatsNewCatalog.latest {
            return release.items.prefix(4).map {
                OnboardingFeature(id: $0.id, icon: $0.icon, label: $0.title)
            }
        }
        return [
            OnboardingFeature(id: "push", icon: "bell.badge.fill", label: "Notifications en temps réel"),
            OnboardingFeature(id: "design", icon: "paintbrush.fill", label: "Nouveau design épuré"),
            OnboardingFeature(id: "map", icon: "map.fill", label: "Cartes et horaires améliorés"),
            OnboardingFeature(id: "perf", icon: "bolt.fill", label: "Performances optimisées"),
        ]
    }

    private var versionLabel: String {
        "Version \(WhatsNewCatalog.releaseMatchingInstalledVersion()?.version ?? AppVersion.display)"
    }

    var body: some View {
        Group {
            if isResolving {
                ZStack {
                    backgroundColor.ignoresSafeArea()
                    ProgressView()
                        .tint(Self.accentBlue)
                }
            } else {
                content
            }
        }
        .task { await resolveSteps() }
        .sheet(isPresented: $showPrivacyPolicy) {
            NavigationStack {
                PrivacyPolicyView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer") { showPrivacyPolicy = false }
                        }
                    }
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            stepDots
                .padding(.top, isTight ? 8 : 12)
                .padding(.bottom, isTight ? 4 : 8)

            Spacer(minLength: 0)

            stepBody
                .opacity(contentOpacity)
                .offset(y: contentOffset)
                .padding(.horizontal, isTight ? 24 : 32)

            Spacer(minLength: 0)

            footer
                .padding(.horizontal, isTight ? 24 : 28)
                .padding(.top, isTight ? 4 : 8)
                .padding(.bottom, isTight ? 16 : 24)
        }
        .background(backgroundColor.ignoresSafeArea())
    }

    private var backgroundColor: Color {
        colorScheme == .dark ? .black : Color(red: 242 / 255, green: 242 / 255, blue: 247 / 255)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255) : .white
    }

    private var cardBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.14)
    }

    // MARK: - Dots

    private var stepDots: some View {
        HStack(spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, _ in
                Capsule()
                    .fill(index <= stepIndex ? Self.accentBlue : Color(.separator))
                    .frame(width: index <= stepIndex ? 24 : 8, height: 8)
                    .animation(.easeInOut(duration: 0.2), value: stepIndex)
            }
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var stepBody: some View {
        switch currentStep {
        case .welcome:
            welcomeStep
        case .location:
            permissionStep(
                icon: "location.fill",
                title: "Géolocalisation",
                subtitle: "Nous utilisons la géolocalisation pour faciliter vos déplacements : repérage sur la carte, arrêts à proximité et itinéraires personnalisés."
            )
        case .notifications:
            permissionStep(
                icon: "bell.fill",
                title: "Notifications",
                subtitle: "Nous utilisons les notifications pour vous alerter en temps réel : retards, perturbations, rappels de trajets et messages importants."
            )
        case .privacy:
            privacyStep
        }
    }

    private var welcomeStep: some View {
        VStack(spacing: 0) {
            Image("busconnect-logo")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: isTight ? 168 : 220)
                .padding(.bottom, isTight ? 16 : 28)

            Text("Bienvenue sur")
                .font(.system(size: isTight ? 20 : 24, weight: .bold))
                .foregroundStyle(.primary)
                .padding(.bottom, 10)

            versionHighlightBadge
                .padding(.bottom, isTight ? 10 : 14)

            Text("Découvrez une expérience repensée pour vos déplacements en transport en commun.")
                .font(.system(size: isTight ? 14 : 16))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)

            VStack(spacing: isTight ? 6 : 12) {
                ForEach(welcomeFeatures) { feature in
                    featureRow(icon: feature.icon, label: feature.label)
                }
            }
            .padding(.top, isTight ? 12 : 28)
        }
    }

    private var versionHighlightBadge: some View {
        Text(versionLabel)
            .font(.system(size: 17, weight: .heavy))
            .foregroundStyle(Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255))
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(Self.highlightYellow, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
            .rotationEffect(.degrees(-3))
    }

    private func permissionStep(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 0) {
            heroIcon(icon)
                .padding(.bottom, isTight ? 16 : 28)

            Text(title)
                .font(.system(size: isTight ? 22 : 28, weight: .heavy))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .tracking(-0.5)

            Text(subtitle)
                .font(.system(size: isTight ? 14 : 16))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.top, isTight ? 8 : 14)
        }
    }

    private var privacyStep: some View {
        VStack(spacing: 0) {
            heroIcon("checkmark.shield.fill")
                .padding(.bottom, isTight ? 16 : 28)

            Text("Protection de vos données personnelles")
                .font(.system(size: isTight ? 20 : 26, weight: .heavy))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .tracking(-0.4)

            (
                Text("Vos données sont protégées et sécurisées. En continuant, vous acceptez notre ")
                + Text("politique de confidentialité").foregroundColor(Self.accentBlue)
                + Text(" pour utiliser Bus Connect.")
            )
            .font(.system(size: isTight ? 14 : 16))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .padding(.top, isTight ? 8 : 14)
            .onTapGesture { showPrivacyPolicy = true }

            VStack(spacing: isTight ? 6 : 12) {
                featureRow(icon: "person.fill", label: "Compte et profil utilisateur")
                featureRow(icon: "bell.fill", label: "Notifications et alertes")
                featureRow(icon: "chart.bar.fill", label: "Statistiques d'utilisation anonymisées")
                featureRow(icon: "megaphone.fill", label: "Publicités pour faire vivre l'app")
            }
            .padding(.top, isTight ? 12 : 28)
        }
    }

    private func heroIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: isTight ? 28 : 36, weight: .semibold))
            .foregroundStyle(Self.accentBlue)
            .frame(width: isTight ? 56 : 88, height: isTight ? 56 : 88)
            .background(cardBackground, in: Circle())
            .overlay(Circle().strokeBorder(cardBorder, lineWidth: 0.5))
    }

    private func featureRow(icon: String, label: String) -> some View {
        HStack(spacing: isTight ? 10 : 14) {
            Image(systemName: icon)
                .font(.system(size: isTight ? 16 : 18, weight: .semibold))
                .foregroundStyle(Self.accentBlue)
                .frame(width: isTight ? 32 : 40, height: isTight ? 32 : 40)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: isTight ? 10 : 12, style: .continuous))

            Text(label)
                .font(.system(size: isTight ? 14 : 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, isTight ? 12 : 16)
        .padding(.vertical, isTight ? 8 : 13)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: isTight ? 12 : 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: isTight ? 12 : 14, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: isTight ? 8 : 12) {
            switch currentStep {
            case .welcome:
                primaryButton(title: "Découvrir", icon: nil) {
                    goNext()
                }

            case .location:
                primaryButton(
                    title: "Activer la géolocalisation",
                    icon: "location.fill",
                    loading: actionLoading
                ) {
                    Task { await handleLocationAccept() }
                }
                secondaryButton(title: "Refuser", disabled: actionLoading) {
                    goNext()
                }

            case .notifications:
                primaryButton(
                    title: "Accepter",
                    icon: "bell.fill",
                    loading: actionLoading
                ) {
                    Task { await handleNotificationsAccept() }
                }
                secondaryButton(title: "Refuser", disabled: actionLoading) {
                    goNext()
                }

            case .privacy:
                primaryButton(
                    title: "J'accepte — C'est sécurisé",
                    icon: "checkmark.shield.fill",
                    loading: actionLoading
                ) {
                    handlePrivacyAccept()
                }
                secondaryButton(title: "Je refuse", disabled: actionLoading) {
                    handlePrivacyRefuse()
                }
            }
        }
    }

    private func primaryButton(
        title: String,
        icon: String?,
        loading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading {
                    ProgressView()
                        .tint(.white)
                } else {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 18, weight: .semibold))
                    }
                    Text(title)
                        .font(.system(size: isTight ? 16 : 17, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(minHeight: isTight ? 48 : 56)
            .padding(.horizontal, 20)
            .background(Self.primaryBlue, in: RoundedRectangle(cornerRadius: isTight ? 14 : 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .opacity(loading ? 0.7 : 1)
    }

    private func secondaryButton(title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: isTight ? 15 : 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: isTight ? 40 : 48)
                .background(cardBackground, in: RoundedRectangle(cornerRadius: isTight ? 14 : 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: isTight ? 14 : 16, style: .continuous)
                        .strokeBorder(cardBorder, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Logic

    private func resolveSteps() async {
        var next: [OnboardingStepId] = [.welcome]

        if !locationHelper.isGranted {
            next.append(.location)
        }

        let pushGranted = await hasPushPermission()
        if !pushGranted {
            next.append(.notifications)
        }

        let rgpd = RgpdConsentStore.shared
        rgpd.reloadConsentState()
        if !rgpd.isAccepted && !rgpd.isRefused {
            next.append(.privacy)
        }

        steps = next
        stepIndex = 0
        isResolving = false
    }

    private func hasPushPermission() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    private func goNext() {
        if isLastStep {
            finish()
            return
        }
        animateTo(stepIndex + 1)
    }

    private func animateTo(_ nextIndex: Int) {
        withAnimation(.easeIn(duration: 0.18)) {
            contentOpacity = 0
            contentOffset = -24
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            stepIndex = nextIndex
            contentOffset = 24
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                contentOpacity = 1
                contentOffset = 0
            }
        }
    }

    private func handleLocationAccept() async {
        actionLoading = true
        _ = await locationHelper.requestPermission()
        if locationHelper.isGranted {
            locationHelper.requestLocationIfPossible()
        }
        actionLoading = false
        goNext()
    }

    private func handleNotificationsAccept() async {
        actionLoading = true
        let granted = await requestPushPermission()
        if granted {
            await MainActor.run {
                UIApplication.shared.registerForRemoteNotifications()
            }
            await DeviceTokenService.shared.uploadCurrentToken()
        }
        actionLoading = false
        goNext()
    }

    private func requestPushPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    private func handlePrivacyAccept() {
        actionLoading = true
        RgpdConsentStore.shared.accept()
        RgpdConsentStore.shared.dismissBanner()
        actionLoading = false
        goNext()
    }

    private func handlePrivacyRefuse() {
        actionLoading = true
        RgpdConsentStore.shared.refuse()
        actionLoading = false
        goNext()
    }

    private func finish() {
        HomeOnboardingStore.markCompleted()
        // Premier parcours : l’onboarding suffit, on n’enchaîne pas sur « Nouveautés ».
        WhatsNewStore.markSeen()
        RgpdConsentStore.shared.refreshBannerVisibility()
        onFinished()
    }
}
