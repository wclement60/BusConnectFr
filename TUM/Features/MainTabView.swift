import SwiftUI
import MapKit
import CoreLocation
import UIKit

struct MainTabView: View {
    @ObservedObject private var contestRouter = ContestRouter.shared
    @ObservedObject private var router = NotificationRouter.shared
    @ObservedObject private var kidnappingRouter = KidnappingAlertRouter.shared
    @ObservedObject private var mouvementSocialRouter = MouvementSocialRouter.shared
    @ObservedObject private var auth = AuthStore.shared
    @Binding var isDarkModeEnabled: Bool
    @StateObject private var menuBadgeVm = MenuViewModel()
    @State private var showMenu = false
    @State private var showAdmin = false
    @State private var showSupport = false
    @State private var showAlerts = false
    @State private var showAuthForSupport = false
    @State private var showAuthViewForSupport = false
    @State private var tabBeforeSupport: Int = 0

    private var tripsTabBadge: Int? {
        auth.isAuthenticated && menuBadgeVm.tripsCount > 0 ? menuBadgeVm.tripsCount : nil
    }

    private var supportTabBadge: Int? {
        menuBadgeVm.pendingTicketsCount > 0 ? menuBadgeVm.pendingTicketsCount : nil
    }

    private var tabSelection: Binding<Int> {
        Binding(
            get: { router.selectedTab },
            set: { newValue in
                if newValue == 3 {
                    if auth.isAuthenticated {
                        showSupport = true
                    } else {
                        tabBeforeSupport = router.selectedTab
                        showAuthForSupport = true
                        // Revert visual tab selection after a tick
                        DispatchQueue.main.async {
                            router.selectedTab = tabBeforeSupport
                        }
                    }
                    return
                }
                if newValue == 4 {
                    showMenu = true
                    return
                }
                router.selectedTab = newValue
                if newValue == 1 {
                    Task { await menuBadgeVm.load() }
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            AppTopBannersInline()

            TabView(selection: tabSelection) {
                HomeView(isDarkModeEnabled: $isDarkModeEnabled)
                    .tabItem { Label("Accueil", systemImage: "house.fill") }
                    .tag(0)

                MyTripsView()
                    .tabItem { Label("Mes trajets", systemImage: "point.topleft.down.curvedto.point.bottomright.up") }
                    .tabBarBadge(tripsTabBadge)
                    .tag(1)

                ProfileView()
                    .tabItem { ProfileTabItem() }
                    .tag(2)

                Color.clear
                    .tabItem { Label("Support", systemImage: "paperplane.fill") }
                    .tabBarBadge(supportTabBadge)
                    .tag(3)

                Color.clear
                    .tabItem { Label("Menu", systemImage: "line.3.horizontal") }
                    .tag(4)
            }
            .background(ProfileTabBarAvatarBridge(selectedTab: router.selectedTab))
        }
        .fullScreenCover(
            item: $kidnappingRouter.pendingAlert,
            onDismiss: { kidnappingRouter.clearPendingAlert() }
        ) { alert in
            NavigationStack {
                KidnappingAlertDetailsView(alert: alert)
            }
        }
        .fullScreenCover(
            item: $mouvementSocialRouter.pendingNavigation,
            onDismiss: { mouvementSocialRouter.clearPendingNavigation() }
        ) { navigation in
            NavigationStack {
                MouvementSocialView(slug: navigation.slug)
            }
        }
        .onChange(of: contestRouter.destination?.id) { _, destinationID in
            guard destinationID != nil else { return }
            showMenu = false
            showSupport = false
            showAlerts = false
            showAdmin = false
            showAuthViewForSupport = false
        }
        .task { await menuBadgeVm.load() }
        .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
            Task { await menuBadgeVm.load() }
        }
        .onChange(of: auth.isAuthenticated) { _ in
            Task { await menuBadgeVm.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
            Task { await menuBadgeVm.load() }
        }
        .sheet(isPresented: $showAlerts) {
            NavigationStack { AlertsView() }
        }
        .sheet(isPresented: $showSupport) {
            NavigationStack { SupportTicketsView() }
        }
        .authRequiredAlert(
            isPresented: $showAuthForSupport,
            message: "Connectez-vous ou créez un compte pour accéder au support et créer des tickets.",
            onSignIn: { showAuthViewForSupport = true },
            onRegister: { showAuthViewForSupport = true }
        )
        .sheet(isPresented: $showAuthViewForSupport) {
            NavigationStack { AuthView() }
                .rgpdBannerOverlay()
        }
        .sheet(isPresented: $showMenu) {
            MenuSheetView(
                isDarkModeEnabled: $isDarkModeEnabled,
                selectedTab: $router.selectedTab,
                showAdmin: $showAdmin
            )
            .environmentObject(menuBadgeVm)
        }
        .sheet(isPresented: $showAdmin) { AdminHomeView() }
        .onChange(of: router.shouldOpenAdmin) { open in
            if open {
                showAdmin = true
                router.shouldOpenAdmin = false
            }
        }
        .onChange(of: router.shouldOpenAlerts) { open in
            if open {
                showAlerts = true
                router.shouldOpenAlerts = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showAlertsSheet)) { _ in
            showAlerts = true
        }
        .onChange(of: showAdmin) { open in
            NativeAppTrackingStore.shared.setScreen(
                open ? NativeAppScreen.admin.path : NativeAppScreen.path(forTab: router.selectedTab)
            )
        }
        .alert("Session expirée", isPresented: $auth.sessionWasInvalidated) {
            Button("OK") { auth.sessionWasInvalidated = false }
        } message: {
            Text("Votre session a expiré. Veuillez vous reconnecter pour continuer à recevoir les notifications.")
        }
    }
}

private extension View {
    /// Badge système dans la tab bar ; aligné avec le menu (≤ 99+, masqué si 0 ou non connecté pour les trajets).
    @ViewBuilder
    func tabBarBadge(_ count: Int?) -> some View {
        if let count, count > 0 {
            self.badge(count > 99 ? "99+" : "\(count)")
        } else {
            self
        }
    }
}

// MARK: - Profile tab item (avatar when signed in)

private struct ProfileTabItem: View {
    @ObservedObject private var auth = AuthStore.shared

    var body: some View {
        if auth.isAuthenticated {
            Image(uiImage: ProfileTabBarIcon.make(from: auth))
                .renderingMode(.original)
                .accessibilityLabel("Mon profil")
        } else {
            Label("Mon profil", systemImage: "person.crop.circle.fill")
        }
    }
}

/// Maintient l'avatar sur l'onglet profil (SwiftUI remet l'icône système à chaque changement d'onglet).
private struct ProfileTabBarAvatarBridge: UIViewControllerRepresentable {
    @ObservedObject private var auth = AuthStore.shared
    let selectedTab: Int

    func makeUIViewController(context: Context) -> ProfileTabBarAvatarController {
        ProfileTabBarAvatarController()
    }

    func updateUIViewController(_ controller: ProfileTabBarAvatarController, context: Context) {
        _ = selectedTab
        controller.refresh(auth: auth)
    }
}

private final class ProfileTabBarAvatarController: UIViewController {
    private static let tabIndex = 2
    private var pendingWorkItem: DispatchWorkItem?

    func refresh(auth: AuthStore) {
        scheduleApply(auth: auth)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scheduleApply(auth: AuthStore.shared)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scheduleApply(auth: AuthStore.shared)
    }

    private func scheduleApply(auth: AuthStore) {
        pendingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.apply(auth: auth)
        }
        pendingWorkItem = work
        DispatchQueue.main.async(execute: work)
    }

    private func apply(auth: AuthStore) {
        guard let tabBarController,
              let items = tabBarController.tabBar.items,
              items.indices.contains(Self.tabIndex) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.apply(auth: auth)
            }
            return
        }

        let item = items[Self.tabIndex]
        item.accessibilityLabel = "Mon profil"

        guard auth.isAuthenticated else {
            item.title = "Mon profil"
            item.image = UIImage(systemName: "person.crop.circle.fill")
            item.selectedImage = nil
            return
        }

        let avatar = ProfileTabBarIcon.make(from: auth)
        item.title = ""
        item.image = avatar
        item.selectedImage = avatar
    }
}

private enum ProfileTabBarIcon {
    private static let pointSize: CGFloat = 25

    private static var rendererFormat: UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = UIScreen.main.scale
        return format
    }

    @MainActor
    static func make(from auth: AuthStore) -> UIImage {
        let image: UIImage
        if let avatar = auth.cachedAvatar {
            image = circularPhoto(avatar)
        } else if let user = auth.currentUser,
                  let remembered = RememberedAccountStore.account,
                  emailsMatch(user.email, remembered.email),
                  let rememberedImage = RememberedAccountStore.avatarImage {
            image = circularPhoto(rememberedImage)
        } else {
            image = initialsCircle(initials: auth.profile?.initials ?? "?")
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private static func emailsMatch(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func circularPhoto(_ image: UIImage) -> UIImage {
        let side = pointSize
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side),
            format: rendererFormat
        )
        return renderer.image { context in
            let rect = CGRect(origin: .zero, size: CGSize(width: side, height: side))
            let cg = context.cgContext

            cg.addEllipse(in: rect)
            cg.clip()

            let drawRect = aspectFillRect(imageSize: image.size, in: rect)
            image.draw(in: drawRect)

            cg.resetClip()
            cg.setStrokeColor(UIColor.separator.cgColor)
            cg.setLineWidth(0.5)
            cg.strokeEllipse(in: rect.insetBy(dx: 0.25, dy: 0.25))
        }
    }

    private static func initialsCircle(initials: String) -> UIImage {
        let side = pointSize
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side),
            format: rendererFormat
        )
        return renderer.image { context in
            let rect = CGRect(origin: .zero, size: CGSize(width: side, height: side))
            let cg = context.cgContext

            cg.setFillColor(UIColor.tertiarySystemFill.cgColor)
            cg.fillEllipse(in: rect)

            let text = String(initials.prefix(2)).uppercased()
            let font = UIFont.systemFont(ofSize: side * 0.38, weight: .semibold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.secondaryLabel
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let textSize = attributed.size()
            let textRect = CGRect(
                x: (side - textSize.width) / 2,
                y: (side - textSize.height) / 2,
                width: textSize.width,
                height: textSize.height
            )
            attributed.draw(in: textRect)

            cg.setStrokeColor(UIColor.separator.cgColor)
            cg.setLineWidth(0.5)
            cg.strokeEllipse(in: rect.insetBy(dx: 0.25, dy: 0.25))
        }
    }

    private static func aspectFillRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(
            x: bounds.midX - width / 2,
            y: bounds.midY - height / 2,
            width: width,
            height: height
        )
    }
}

// MARK: - Menu Sheet ViewModel

@MainActor
final class MenuViewModel: ObservableObject {
    @Published var tripsCount: Int = 0
    @Published var activeAlertsCount: Int = 0
    @Published var pendingTicketsCount: Int = 0

    func load() async {
        async let trips: () = loadTrips()
        async let alerts: () = loadAlerts()
        async let tickets: () = loadTickets()
        _ = await (trips, alerts, tickets)
    }

    private func loadTrips() async {
        guard let userId = AuthStore.shared.currentUser?.id else { tripsCount = 0; return }
        tripsCount = (try? await SupabaseService.shared.fetchFavoriteTrips(userId: userId))?.count ?? 0
    }

    private func loadAlerts() async {
        activeAlertsCount = (try? await MenuAlertFetcher.fetchActiveCount()) ?? 0
    }

    private func loadTickets() async {
        guard AuthStore.shared.isAuthenticated else { pendingTicketsCount = 0; return }
        let tickets = (try? await SupabaseService.shared.getUserTickets()) ?? []
        pendingTicketsCount = tickets.filter {
            $0.status == "waiting_user" || $0.status == "open" || $0.status == "in_progress"
        }.count
    }
}

// Compteur menu — Oise Mob + Instant System (Amétis).
private enum MenuAlertFetcher {
    static func fetchActiveCount() async throws -> Int {
        try await OiseMobDisruptionService.shared.fetchDisruptions().count
    }
}

// MARK: - Menu Sheet

struct MenuSheetView: View {
    @Binding var isDarkModeEnabled: Bool
    @Binding var selectedTab: Int
    @Binding var showAdmin: Bool
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared
    @ObservedObject private var mouvementSocial = MouvementSocialEventsStore.shared
    @ObservedObject private var adConsent = AdConsentManager.shared
    @ObservedObject private var contests = ContestStore.shared
    @EnvironmentObject private var vm: MenuViewModel
    @State private var showAuth = false
    @State private var showBlogs = false
    @State private var showSupport = false
    @State private var showRgpdPreferences = false
    @State private var showPrivacyPolicy = false
    @State private var showLegalNotice = false
    @State private var showTermsOfUse = false
    @State private var showPartners = false

    var body: some View {
        NavigationStack {
            List {
                accountSection
                navigationSection

                if !mouvementSocial.activeEvents.isEmpty {
                    socialMovementsSection
                }

                preferencesSection
                legalSection
                helpSection
                footerSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .task {
                await vm.load()
                await mouvementSocial.refresh()
                await adConsent.refreshForSettings()
            }
            .navigationDestination(isPresented: $showAuth) { AuthView() }
            .navigationDestination(isPresented: $showBlogs) { BlogsListView() }
            .sheet(isPresented: $showSupport) {
                NavigationStack { SupportTicketsView() }
            }
            .sheet(isPresented: $showRgpdPreferences) {
                NavigationStack { RgpdPreferencesView() }
            }
            .sheet(isPresented: $showPrivacyPolicy) {
                NavigationStack { PrivacyPolicyView() }
            }
            .sheet(isPresented: $showLegalNotice) {
                NavigationStack { LegalNoticeView() }
            }
            .sheet(isPresented: $showTermsOfUse) {
                NavigationStack { TermsOfUseView() }
            }
            .sheet(isPresented: $showPartners) {
                NavigationStack { PartnersView() }
            }
            .alert("Préférences publicitaires", isPresented: Binding(
                get: { adConsent.presentationError != nil },
                set: { if !$0 { adConsent.clearPresentationError() } }
            )) {
                Button("OK", role: .cancel) { adConsent.clearPresentationError() }
            } message: {
                Text(adConsent.presentationError ?? "")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modifier(MenuSheetPresentationStyle())
        .preferredColorScheme(
            (connectPlus.canUseDarkMode && isDarkModeEnabled) ? .dark : .light
        )
    }

    // MARK: - Sections

    private var accountSection: some View {
        let showRoleBadge = auth.isAuthenticated && admin.hasAdminAccess && !admin.roleBadges.isEmpty

        return Section {
            ZStack(alignment: .topTrailing) {
                Button { navigateTo(tab: 2) } label: {
                    HStack(spacing: 12) {
                        avatarView
                            .frame(width: 48, height: 48)
                            .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(auth.isAuthenticated ? (auth.profile?.displayName ?? "Mon compte") : "Se connecter")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            if auth.isAuthenticated, let email = auth.currentUser?.email {
                                Text(email)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text("Accéder à votre profil")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.trailing, showRoleBadge ? 72 : 0)
                    .padding(.top, showRoleBadge ? 4 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                if showRoleBadge {
                    AdminRoleCornerBadge(badges: admin.roleBadges)
                        .padding(.top, 6)
                        .padding(.trailing, 2)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var navigationSection: some View {
        Section("Navigation") {
            menuLink("Accueil", icon: "house") { navigateTo(tab: 0) }

            menuLink(
                "Mes trajets",
                icon: "arrow.triangle.swap",
                badge: auth.isAuthenticated && vm.tripsCount > 0 ? vm.tripsCount : nil
            ) { navigateTo(tab: 1) }

            menuLink(
                "Info Trafic",
                icon: "exclamationmark.triangle",
                badge: vm.activeAlertsCount > 0 ? vm.activeAlertsCount : nil
            ) { dismissThen { NotificationCenter.default.post(name: .showAlertsSheet, object: nil) } }

            if contests.hasVisibleContests {
                menuLink("Jeux concours", icon: "gift") {
                    dismissThen { ContestRouter.shared.show() }
                }
            }

            menuLink("Blogs", icon: "newspaper") { showBlogs = true }

            menuLink("Plan interactif", icon: "map") {
                dismissThen {
                    selectedTab = 0
                    NotificationCenter.default.post(name: .showInteractivePlan, object: nil)
                }
            }

            menuLink("Horaires de train", icon: "tram.fill") {
                dismissThen {
                    selectedTab = 0
                    NotificationCenter.default.post(name: .showTrainSchedules, object: nil)
                }
            }

            menuDisabledRow(
                "Calcul d'itinéraire",
                icon: "point.topleft.down.curvedto.point.bottomright.up",
                note: "Bientôt"
            )
        }
    }

    @ViewBuilder
    private var socialMovementsSection: some View {
        Section("Mouvements sociaux") {
            ForEach(mouvementSocial.activeEvents) { event in
                Button {
                    dismissThen {
                        MouvementSocialRouter.shared.open(slug: event.slug)
                    }
                } label: {
                    menuLabel(event.pageTitle, icon: "burst.fill", subtitle: event.pageDate)
                }
            }
        }
    }

    private var preferencesSection: some View {
        Section("Préférences") {
            if connectPlus.canUseDarkMode {
                Toggle(isOn: $isDarkModeEnabled) {
                    Label(
                        isDarkModeEnabled ? "Mode clair" : "Mode sombre",
                        systemImage: isDarkModeEnabled ? "sun.max" : "moon"
                    )
                }
            } else {
                NavigationLink {
                    ConnectPlusView()
                } label: {
                    HStack {
                        Label("Mode sombre", systemImage: "moon")
                        Spacer()
                        Text("CONNECT+")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
            }

            if auth.isAuthenticated, admin.hasAdminAccess {
                menuLink("Administration", icon: "shield.lefthalf.filled") {
                    dismissThen { showAdmin = true }
                }
            }
        }
    }

    private var legalSection: some View {
        Section("Informations") {
            menuLink("Politique de confidentialité", icon: "doc.text") { showPrivacyPolicy = true }
            menuLink("Conditions d'utilisation (EULA)", icon: "doc.plaintext") { showTermsOfUse = true }
            menuLink("Mentions légales", icon: "building.columns") { showLegalNotice = true }
            menuLink("Nos partenaires", icon: "person.2") { showPartners = true }
            if adConsent.canManageAdPreferences {
                Button {
                    adConsent.presentPrivacyOptionsForm()
                } label: {
                    Label("Préférences publicitaires", systemImage: "megaphone")
                }
            }
            menuLink("Mes données personnelles", icon: "hand.raised") { showRgpdPreferences = true }
        }
    }

    private var helpSection: some View {
        Section("Aide") {
            menuLink("Découvrir l'application", icon: "sparkles") {
                dismissThen {
                    NotificationCenter.default.post(name: .showHomeOnboarding, object: nil)
                    selectedTab = 0
                }
            }

            Button {
                if auth.isAuthenticated { showSupport = true } else { showAuth = true }
            } label: {
                HStack {
                    Label("Tickets support", systemImage: "bubble.left.and.bubble.right")
                    Spacer(minLength: 8)
                    if vm.pendingTicketsCount > 0 {
                        Text("\(vm.pendingTicketsCount)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.orange, in: Capsule())
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        Section {
            MenuLegalFooterView()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    // MARK: - Row builders

    private func menuLink(
        _ title: String,
        icon: String,
        subtitle: String? = nil,
        badge: Int? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                menuLabel(title, icon: icon, subtitle: subtitle)
                Spacer(minLength: 8)
                if let badge, badge > 0 {
                    menuBadge(badge)
                }
            }
        }
    }

    private func menuBadge(_ count: Int) -> some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.red, in: Capsule())
    }

    private func menuLabel(_ title: String, icon: String, subtitle: String? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func menuDisabledRow(_ title: String, icon: String, note: String) -> some View {
        HStack(spacing: 12) {
            menuLabel(title, icon: icon)
            Spacer(minLength: 8)
            Text(note)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("\(title), \(note)")
    }

    @ViewBuilder
    private var avatarView: some View {
        if let url = auth.profile?.avatarURL {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().scaledToFill()
                default:
                    initialsCircle
                }
            }
        } else {
            initialsCircle
        }
    }

    private var initialsCircle: some View {
        ZStack {
            Circle().fill(Color(.tertiarySystemFill))
            Text(auth.profile?.initials ?? (auth.isAuthenticated ? "?" : "👤"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Navigation helper

    private func navigateTo(tab: Int) {
        dismissThen {
            if tab == 0 {
                NotificationCenter.default.post(name: .popHomeToRoot, object: nil)
            }
            selectedTab = tab
        }
    }

    private func dismissThen(_ action: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: action)
    }
}

private struct MenuSheetPresentationStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationBackground(.regularMaterial)
        } else {
            content
        }
    }
}

// MARK: - Networks browser (onglet Lignes)

struct NetworksView: View {
    @StateObject private var vm = HomeViewModel()
    @State private var search = ""
    @State private var pendingNetworkFavoriteRemoval: (network: BusNetwork, lineCount: Int)?

    private var searchTrimmed: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredGroups: [(region: String, networks: [BusNetwork])] {
        guard !searchTrimmed.isEmpty else { return vm.networksByRegion }
        let q = searchTrimmed.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        return vm.networksByRegion.compactMap { group in
            let filtered = group.networks.filter {
                $0.networkName.folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(q)
                    || $0.agencyName.folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(q)
            }
            return filtered.isEmpty ? nil : (region: group.region, networks: filtered)
        }
    }

    private var networksLineSearchEmpty: Bool {
        guard !searchTrimmed.isEmpty else { return false }
        guard !vm.globalLineSearchLoading else { return false }
        let hasNetworks = filteredGroups.contains { !$0.networks.isEmpty }
        let hasLines = !vm.globalLineSearchResults.isEmpty
        return !hasNetworks && !hasLines
    }

    @ViewBuilder
    private var networksViewLineHitsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if vm.globalLineSearchLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Recherche des lignes…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
            if !vm.globalLineSearchResults.isEmpty {
                Text("Lignes")
                    .font(.headline)
                    .padding(.horizontal, 16)
                VStack(spacing: 0) {
                    ForEach(vm.globalLineSearchResults) { hit in
                        NavigationLink(value: hit.route) {
                            GlobalLineSearchRow(hit: hit)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(.separator).opacity(0.15), lineWidth: 0.5)
                )
                .padding(.horizontal, 16)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading {
                    LoadingView()
                } else if let error = vm.error {
                    ErrorView(message: error) { Task { await vm.refresh() } }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if !searchTrimmed.isEmpty {
                                networksViewLineHitsSection
                            }
                            ForEach(filteredGroups, id: \.region) { group in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(group.region)
                                        .font(.headline)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 16)

                                    LazyVGrid(
                                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                        spacing: 10
                                    ) {
                                        ForEach(group.networks) { network in
                                            NavigationLink {
                                                LinesView(network: network, presentInterstitialOnOpen: true)
                                            } label: {
                                                NetworkCard(
                                                    network: network,
                                                    isFavorite: vm.favoriteNetworkIds.contains(network.networkId),
                                                    vm: vm,
                                                    onFavoriteTap: { handleNetworkFavoriteToggle(network) }
                                                )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                            if networksLineSearchEmpty {
                                Text("Aucun réseau ni ligne ne correspond à « \(searchTrimmed) ».")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 24)
                            }
                        }
                        .padding(.vertical, 16)
                    }
                }
            }
            .navigationTitle("Réseaux")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $search, prompt: "Rechercher un réseau ou une ligne")
            .onChange(of: search) { newValue in
                vm.scheduleGlobalLineSearch(query: newValue)
            }
            .onDisappear {
                vm.cancelScheduledLineSearch()
            }
            .navigationDestination(for: BusRoute.self) { route in
                DirectRouteFlowView(
                    route: route,
                    networkType: vm.networksByRegion.flatMap(\.networks).first {
                        SupabaseService.networkIdsMatch($0.networkId, route.networkId)
                    }?.networkType
                        ?? vm.favoriteNetworks.first {
                            SupabaseService.networkIdsMatch($0.networkId, route.networkId)
                        }?.networkType
                        ?? vm.globalLineSearchResults.first {
                            SupabaseService.networkIdsMatch($0.network.networkId, route.networkId)
                        }?.network.networkType
                )
            }
            .task { await vm.load() }
            .refreshable { await vm.refresh() }
            .alert("Retirer ce réseau ?", isPresented: Binding(
                get: { pendingNetworkFavoriteRemoval != nil },
                set: { if !$0 { pendingNetworkFavoriteRemoval = nil } }
            )) {
                Button("Retirer", role: .destructive) {
                    if let p = pendingNetworkFavoriteRemoval {
                        pendingNetworkFavoriteRemoval = nil
                        Task {
                            _ = await vm.toggleFavorite(
                                network: p.network,
                                confirmRemoveDespiteFavoriteLines: true
                            )
                        }
                    }
                }
                Button("Annuler", role: .cancel) {
                    pendingNetworkFavoriteRemoval = nil
                }
            } message: {
                Text(networksViewFavoriteRemovalMessage)
            }
            .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
                Task { await vm.loadFavoriteNetworks() }
            }
        }
    }

    private var networksViewFavoriteRemovalMessage: String {
        guard let p = pendingNetworkFavoriteRemoval else { return "" }
        let n = p.lineCount
        let word = n == 1 ? "ligne" : "lignes"
        return "Êtes-vous sûr de vouloir retirer le réseau \(p.network.networkName) des favoris ? Vous avez \(n) \(word) en favori sur ce réseau ; elles seront retirées avec le réseau."
    }

    private func handleNetworkFavoriteToggle(_ network: BusNetwork) {
        Task {
            let outcome = await vm.toggleFavorite(network: network)
            switch outcome {
            case .completed:
                break
            case .needsConfirmation(let net, let count):
                pendingNetworkFavoriteRemoval = (net, count)
            }
        }
    }
}

// MARK: - Bus en approche (CONNECT+)

struct BusApproachingNotificationRow: View {
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var notificationPrefs = NotificationPreferencesStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared

    private var isConnectPlusMember: Bool {
        connectPlus.hasConnectPlusAccess
    }

    var body: some View {
        Group {
            if isConnectPlusMember {
                toggleRow(
                    subtitle: "Quand votre bus arrive bientôt à l'arrêt de départ",
                    isEnabled: true,
                    isOn: Binding(
                        get: { notificationPrefs.busApproaching },
                        set: { notificationPrefs.setBusApproaching($0) }
                    )
                )
            } else {
                NavigationLink {
                    ConnectPlusView()
                } label: {
                    toggleRow(
                        subtitle: "Alerte avant l'arrivée du bus · réservé CONNECT+",
                        isEnabled: false,
                        isOn: .constant(false)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: isConnectPlusMember) { _ in
            notificationPrefs.enforceConnectPlusAccess()
        }
    }

    private func toggleRow(subtitle: String, isEnabled: Bool, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((isEnabled ? Self.accentCyan : Color.secondary).opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: "bus.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isEnabled ? Self.accentCyan : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Bus en approche")
                        .font(.body)
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    Text("CONNECT+")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .disabled(!isEnabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.72)
    }
}

// MARK: - My trips (onglet Mes trajets)

private enum FavoriteTripCollection: String, CaseIterable, Identifiable {
    case day = "Par jour"
    case saved = "Tous mes favoris"
    var id: Self { self }
}

struct MyTripsView: View {
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var router = NotificationRouter.shared
    @StateObject private var vm = MyTripsViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var collection: FavoriteTripCollection = .day
    @State private var selectedDate = Date()
    @State private var followsToday = true
    @State private var showCalendar = false
    @State private var showAddTrip = false
    @State private var showAuth = false
    @State private var alertsTrip: FavoriteTrip?
    @State private var tripToRemove: FavoriteTrip?
    @State private var isVisible = false
    @State private var isPreparingDay = false
    @State private var feedback: String?
    @State private var tripNetworks: [String: BusNetwork] = [:]

    private var favoriteNetworkIds: [String] {
        Array(Set(vm.favoriteTrips.map(\.networkId))).sorted()
    }

    private var screenIsActive: Bool {
        isVisible && scenePhase == .active && router.selectedTab == 1
            && !showAddTrip && alertsTrip == nil && !showAuth
    }

    private var monitoringKey: String {
        "\(auth.currentUser?.id ?? "")|\(DateFormatter.shortDate.string(from: trackingDate))|\(screenIsActive)|\(collection.rawValue)"
    }

    private var trackingDate: Date { collection == .saved ? Date() : selectedDate }

    private var savedTrips: [FavoriteTrip] {
        vm.favoriteTrips.sorted { lhs, rhs in
            let leftPaused = lhs.effectiveAlertPreferences.weekdays.isEmpty
            let rightPaused = rhs.effectiveAlertPreferences.weekdays.isEmpty
            if leftPaused != rightPaused { return !leftPaused }
            let leftTime = FavoriteTripTrackingPolicy.clockMinutes(lhs.scheduledDepartureTime ?? vm.tripDetails[lhs.id]?.departureTime) ?? Int.max
            let rightTime = FavoriteTripTrackingPolicy.clockMinutes(rhs.scheduledDepartureTime ?? vm.tripDetails[rhs.id]?.departureTime) ?? Int.max
            if leftTime != rightTime { return leftTime < rightTime }
            return lhs.id < rhs.id
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if auth.currentUser == nil {
                        signedOutContent
                    } else if vm.isLoading && vm.favoriteTrips.isEmpty {
                        ProgressView("Chargement de vos favoris…")
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        favoritesContent
                    }
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Mes trajets")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if auth.currentUser != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showAddTrip = true } label: {
                            Label("Ajouter", systemImage: "plus")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel("Ajouter un trajet favori")
                    }
                }
            }
            .onAppear { isVisible = true; updateTodayIfNeeded() }
            .onDisappear { isVisible = false; vm.stopTracking() }
            .onChange(of: scenePhase) { phase in
                if phase == .active { updateTodayIfNeeded() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                updateTodayIfNeeded()
            }
            .task(id: monitoringKey) {
                guard screenIsActive else { vm.stopTracking(); return }
                let date = trackingDate
                isPreparingDay = collection == .day
                await vm.load(for: date)
                guard !Task.isCancelled else { return }
                if collection == .day && vm.errorMessage == nil { await vm.checkCalendar(for: date) }
                guard !Task.isCancelled else { return }
                isPreparingDay = false
                await vm.monitor(for: date)
            }
            .refreshable { await reloadFavorites() }
            .task(id: favoriteNetworkIds) {
                guard !favoriteNetworkIds.isEmpty else { tripNetworks = [:]; return }
                // Un catalogue partagé avec l'ajout : recherche et cartes restent locales.
                guard let networks = try? await FavoriteTripCatalogService.shared.networks(), !Task.isCancelled else { return }
                tripNetworks = Dictionary(networks.map { ($0.networkId, $0) }, uniquingKeysWith: { first, _ in first })
            }
            .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
                vm.invalidateFavorites()
                guard screenIsActive else { return }
                Task { await reloadFavorites() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { notification in
                vm.invalidatePublishedGTFS(networkId: notification.object as? String)
                guard screenIsActive else { return }
                Task { await reloadFavorites() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
                guard screenIsActive else { return }
                Task { await reloadFavorites() }
            }
            .sheet(item: $alertsTrip) { trip in
                FavoriteTripAlertsSheet(trip: trip,
                    network: networkMetadata(for: trip.networkId)) {
                    alertsTrip = nil
                    feedback = "Les réglages de votre trajet sont enregistrés."
                }
            }
            .sheet(isPresented: $showAddTrip) {
                AddFavoriteTripView {
                    showAddTrip = false
                    collection = .saved
                    feedback = "Votre favori est enregistré."
                }
            }
            .sheet(isPresented: $showAuth, onDismiss: {
                if auth.currentUser != nil { router.selectedTab = 1 }
            }) {
                NavigationStack { AuthView() }
                    .rgpdBannerOverlay()
            }
            .confirmationDialog(
                "Retirer ce trajet des favoris ?",
                isPresented: Binding(
                    get: { tripToRemove != nil },
                    set: { if !$0 { tripToRemove = nil } }
                ),
                titleVisibility: .visible,
                presenting: tripToRemove
            ) { trip in
                Button("Retirer le favori", role: .destructive) {
                    tripToRemove = nil
                    Task {
                        if await vm.removeTrip(trip) { feedback = "Le trajet a été retiré des favoris." }
                    }
                }
                Button("Garder le trajet", role: .cancel) { tripToRemove = nil }
            } message: { trip in
                Text("Ligne \(trip.lineDisplayName) · \(trip.departureStopName) → \(trip.arrivalStopName). Vous pourrez l’ajouter à nouveau depuis les horaires.")
            }
            .task(id: feedback) {
                guard feedback != nil else { return }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
                feedback = nil
            }
            .trackNativeScreen(NativeAppScreen.trips.path)
        }
    }

    @ViewBuilder
    private var favoritesContent: some View {
        if let feedback {
            Label(feedback, systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(FavoriteTripDisplay.liveColor)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityAddTraits(.updatesFrequently)
        }

        if let error = vm.errorMessage {
            VStack(alignment: .leading, spacing: 10) {
                Label(error, systemImage: "wifi.exclamationmark")
                    .font(.subheadline)
                Button("Réessayer") { Task { await reloadFavorites() } }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }

        if vm.favoriteTrips.isEmpty {
            if vm.errorMessage == nil { firstFavoriteContent }
        } else {
            Picker("Afficher les trajets", selection: $collection) {
                ForEach(FavoriteTripCollection.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

            if collection == .day {
                dateSelector
                dailyTrips
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(savedTrips.count) favori\(savedTrips.count > 1 ? "s" : "") enregistré\(savedTrips.count > 1 ? "s" : "")")
                        .font(.headline)
                    Text("Retrouvez tous vos trajets ici, même ceux en pause.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(savedTrips) { trip in
                    tripCard(trip, showsTracking: trip.effectiveAlertPreferences.runsOnSelectedWeekday(trackingDate)
                        && FavoriteTripTrackingPolicy.isNearTrip(
                            departure: vm.tripDetails[trip.id]?.effectiveDepartureTime ?? trip.scheduledDepartureTime,
                            arrival: vm.tripDetails[trip.id]?.effectiveArrivalTime ?? trip.scheduledArrivalTime,
                            serviceDate: trackingDate, now: Date(), gtfsTimeZone: vm.tripDetails[trip.id]?.gtfsTimeZone
                        ))
                }
            }
        }
    }

    @ViewBuilder
    private var dailyTrips: some View {
        let trips = vm.sortedTrips(for: selectedDate)
        let upcoming = trips.filter { !FavoriteTripDisplay.hasEnded($0, detail: vm.tripDetails[$0.id], date: selectedDate) }
        let completed = trips.filter { FavoriteTripDisplay.hasEnded($0, detail: vm.tripDetails[$0.id], date: selectedDate) }
        if isPreparingDay || vm.isCheckingCalendar {
            ProgressView("Recherche de vos trajets pour ce jour…")
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 100)
        } else if trips.isEmpty && vm.errorMessage != nil {
            Text("Le calendrier n’a pas pu être vérifié. Vos favoris restent accessibles dans Tous mes favoris.")
                .font(.subheadline).foregroundStyle(.secondary)
                .padding(20)
                .frame(maxWidth: .infinity)
        } else if trips.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "calendar")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                Text("Pas de trajet prévu ce jour")
                    .font(.title3.weight(.semibold))
                Text("Vos favoris sont toujours enregistrés. Choisissez un autre jour ou modifiez les jours de vos trajets.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Voir tous mes favoris") { collection = .saved }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        } else {
            if !upcoming.isEmpty {
                sectionHeading(Calendar.current.isDateInToday(selectedDate) ? "À venir" : "Trajets prévus", count: upcoming.count)
                ForEach(upcoming) { trip in tripCard(trip, showsTracking: true) }
            }
            if !completed.isEmpty {
                sectionHeading("Déjà passés", count: completed.count)
                ForEach(completed) { trip in tripCard(trip, showsTracking: true) }
            }
        }
    }

    private func sectionHeading(_ title: String, count: Int) -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Text("\(count) trajet\(count > 1 ? "s" : "")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func tripCard(_ trip: FavoriteTrip, showsTracking: Bool) -> some View {
        FavoriteTripCard(
            trip: trip,
            network: networkMetadata(for: trip.networkId),
            detail: vm.tripDetails[trip.id], selectedDate: trackingDate,
            showsTracking: showsTracking, isRemoving: vm.removingTripIDs.contains(trip.id),
            onEdit: { alertsTrip = trip },
            onDelete: { tripToRemove = trip },
            onShowCalendar: {
                let preferences = trip.effectiveAlertPreferences
                let today = Date()
                selectedDate = (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }
                    .first(where: { preferences.runsOnSelectedWeekday($0) }) ?? today
                followsToday = Calendar.current.isDateInToday(selectedDate)
                collection = .day
                showCalendar = true
            }
        )
    }

    private func networkMetadata(for networkId: String) -> BusNetwork? {
        if IDFMTransportSource.matches(networkId) {
            let metadata = tripNetworks[networkId] ?? tripNetworks.values.first { IDFMTransportSource.matches($0.networkId) }
            return IDFMTransportSource.configuredNetwork(from: metadata)
        }
        return tripNetworks[networkId]
    }

    private var signedOutContent: some View {
        VStack(spacing: 18) {
            Image(systemName: "star.circle.fill")
                .font(.system(size: 60, weight: .light))
                .foregroundStyle(.blue)
            Text("Vos trajets, au même endroit")
                .font(.title2.weight(.bold))
            Text("Enregistrez les bus que vous prenez, choisissez vos jours et retrouvez leurs horaires facilement.")
                .font(.body)
                .foregroundStyle(.secondary)
            Button("Se connecter") { showAuth = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity)
    }

    private var firstFavoriteContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "star.circle.fill")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.blue)
                Text("Gardez vos trajets à portée de main")
                    .font(.title2.weight(.bold))
                Text("Votre bus du matin, le retour à la maison… Retrouvez ici les trajets que vous prenez souvent.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                introductoryStep("1", title: "Choisissez votre bus", detail: "Choisissez un réseau, une ligne et un départ.")
                introductoryStep("2", title: "Indiquez vos arrêts", detail: "L’arrêt où vous montez et celui où vous descendez.")
                introductoryStep("3", title: "Choisissez vos jours", detail: "Ajoutez des alertes si vous le souhaitez.")
            }
            Button { showAddTrip = true } label: {
                Label("Ajouter mon premier trajet", systemImage: "plus")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(22)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private func introductoryStep(_ number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.blue)
                .frame(width: 30, height: 30)
                .background(Color.blue.opacity(0.09), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var dateSelector: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                dateShortcut("Aujourd’hui", date: Date(), followsToday: true)
                dateShortcut("Demain", date: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date(), followsToday: false)
                Spacer(minLength: 0)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showCalendar.toggle() }
                } label: {
                    Image(systemName: "calendar")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(showCalendar ? Color.blue.opacity(0.1) : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
                .accessibilityLabel("Choisir une autre date")
                .accessibilityValue(showCalendar ? "Calendrier ouvert" : "Calendrier fermé")
            }
            Text(DateFormatter.longFrenchDate.string(from: selectedDate).capitalized)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if showCalendar {
                DatePicker("Date de vos trajets", selection: Binding(
                    get: { selectedDate },
                    set: { selectedDate = $0; followsToday = Calendar.current.isDateInToday($0) }
                ), displayedComponents: [.date])
                    .datePickerStyle(.graphical)
                    .environment(\.locale, Locale(identifier: "fr_FR"))
                    .padding(6)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private func dateShortcut(_ title: String, date: Date, followsToday: Bool) -> some View {
        let selected = Calendar.current.isDate(date, inSameDayAs: selectedDate)
        return Button {
            selectedDate = date
            self.followsToday = followsToday
            showCalendar = false
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(selected ? Color.blue : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func updateTodayIfNeeded() {
        if followsToday && !Calendar.current.isDateInToday(selectedDate) { selectedDate = Date() }
    }

    private func reloadFavorites() async {
        guard screenIsActive else { return }
        let date = trackingDate
        await vm.load(for: date, force: true)
        guard !Task.isCancelled, screenIsActive else { return }
        if collection == .day && vm.errorMessage == nil { await vm.checkCalendar(for: date) }
        await vm.refreshRealtime(for: date)
    }
}

/// Display metadata may be refreshed without changing the persisted favorite's
/// identity, selected times or notification preferences.
private struct FavoriteTripCardMetadata {
    let lineName: String
    let headsign: String
    let departureStopName: String
    let arrivalStopName: String

    init(trip: FavoriteTrip, detail: FavoriteTripDetail?) {
        func nonEmpty(_ value: String?) -> String? {
            let name = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return name?.isEmpty == false ? name : nil
        }
        let api = IDFMTransportSource.matches(trip.networkId) || detail?.gtfsScheduleConfirmed == true ? detail : nil
        lineName = nonEmpty(api?.route?.routeShortName) ?? trip.lineDisplayName
        departureStopName = nonEmpty(api?.departureStopName) ?? trip.departureStopName
        arrivalStopName = nonEmpty(api?.arrivalStopName) ?? trip.arrivalStopName
        headsign = nonEmpty(api?.headsign) ?? nonEmpty(trip.tripHeadsign) ?? arrivalStopName
    }
}

private struct FavoriteTripCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var notificationPrefs = NotificationPreferencesStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    let trip: FavoriteTrip
    var network: BusNetwork? = nil
    let detail: FavoriteTripDetail?
    let selectedDate: Date
    let showsTracking: Bool
    let isRemoving: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onShowCalendar: () -> Void

    private var isPaused: Bool { trip.effectiveAlertPreferences.weekdays.isEmpty }
    private var metadata: FavoriteTripCardMetadata { .init(trip: trip, detail: detail) }
    private var idfmRoute: BusRoute? { IDFMTransportSource.matches(trip.networkId) ? detail?.route : nil }
    private var lineBadgeLabel: String {
        idfmRoute.map { IDFMTransportSource.badgeLabel(for: $0) } ?? metadata.lineName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            FavoriteTripNetworkIdentity(networkId: trip.networkId, network: network, compact: true)
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 5) {
                    if let mode = idfmRoute.flatMap({ IDFMTransportSource.badgeMode(for: $0) }),
                       let symbol = IDFMTransportSource.badgeSymbol(forMode: mode) {
                        Image(systemName: symbol).accessibilityLabel(mode)
                    }
                    Text(lineBadgeLabel)
                }
                    .font(.title3.weight(.bold))
                    .foregroundStyle(idfmRoute?.badgeTextColor ?? trip.badgeTextColor)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 46, minHeight: 36)
                    .background(idfmRoute?.badgeColor ?? trip.badgeColor, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Direction")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(metadata.headsign)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isRemoving {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    Menu {
                        Button("Retirer des favoris", systemImage: "trash", role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Autres actions pour le trajet de \(metadata.departureStopName) à \(metadata.arrivalStopName)")
                }
            }

            if showsTracking {
                TimelineView(.periodic(from: .now, by: 10)) { context in
                    VStack(alignment: .leading, spacing: 16) {
                        stopRows(now: context.date)
                        trackingStatus(now: context.date)
                        approachingAlertNotice(now: context.date)
                    }
                }
            } else {
                stopRows(now: Date())
                if let notice = detail?.scheduleNotice, detail?.gtfsScheduleConfirmed == false {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Label(FavoriteTripDisplay.weekdays(trip.effectiveAlertPreferences.weekdays),
                      systemImage: isPaused ? "pause.circle" : "calendar")
                    .font(.subheadline)
                    .foregroundStyle(isPaused ? Color.orange : Color.secondary)
                if isPaused {
                    Text("Choisissez des jours pour retrouver ce trajet dans votre calendrier.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                approachingAlertNotice(now: Date())
            }

            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { editButton; Spacer(minLength: 8); openButton }
                VStack(alignment: .leading, spacing: 4) { openButton; editButton }
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
        .disabled(isRemoving)
    }

    private func approachingAlertBlocker(now: Date) -> String? {
        guard !IDFMTransportSource.matches(trip.networkId),
              trip.alertPreferences?.approaching == true, !isPaused,
              !FavoriteTripDisplay.hasEnded(trip, detail: detail, date: selectedDate, now: now),
              !(showsTracking && detail?.displayCancelled == true),
              auth.isAuthenticated, !auth.isLoading, auth.profile != nil,
              connectPlus.hasCompletedInitialRefresh else { return nil }
        if !connectPlus.hasConnectPlusAccess { return "Alertes d’approche : CONNECT+ requis" }
        if !notificationPrefs.busApproaching { return "Alertes d’approche désactivées" }
        return nil
    }

    @ViewBuilder
    private func approachingAlertNotice(now: Date) -> some View {
        if let message = approachingAlertBlocker(now: now) {
            Button(action: onEdit) {
                HStack(spacing: 10) {
                    Image(systemName: "bell.slash")
                        .accessibilityHidden(true)
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .accessibilityHint("Ouvre les réglages des alertes de ce trajet.")
        }
    }

    private var editButton: some View {
        Button(action: onEdit) {
            Label(isPaused ? "Choisir les jours" : "Modifier", systemImage: isPaused ? "calendar.badge.plus" : "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.blue)
        .accessibilityLabel("Modifier les jours et alertes du trajet de \(metadata.departureStopName) à \(metadata.arrivalStopName)")
    }

    @ViewBuilder
    private var openButton: some View {
        if showsTracking, let route = detail?.route {
            NavigationLink {
                LineScheduleDestination(
                    route: route, directionId: trip.directionId ?? 0,
                    directionName: metadata.headsign, preloadedDirections: [],
                    initialFavoriteTrip: trip, initialDate: selectedDate
                )
            } label: {
                Label("Voir le trajet", systemImage: "arrow.up.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .foregroundStyle(.blue)
        } else if !showsTracking && !isPaused {
            Button(action: onShowCalendar) {
                Label("Voir au calendrier", systemImage: "calendar")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
        }
    }

    private func stopRows(now: Date) -> some View {
        let departure = detail?.departureTime ?? trip.scheduledDepartureTime
        let arrival = detail?.arrivalTime ?? trip.scheduledArrivalTime
        return VStack(alignment: .leading, spacing: 14) {
            stopRow(name: metadata.departureStopName, caption: "Départ", symbol: "circle.fill",
                    scheduled: departure,
                    scheduledDate: FavoriteTripTrackingPolicy.scheduledDate(departure, serviceDate: selectedDate, gtfsTimeZone: detail?.gtfsTimeZone),
                    delay: showsTracking ? detail?.displayDepartureDelay : nil,
                    expected: showsTracking ? detail?.departurePrediction?.value(at: now) : nil)
            stopRow(name: metadata.arrivalStopName, caption: "Arrivée", symbol: "mappin.circle.fill",
                    scheduled: arrival,
                    scheduledDate: FavoriteTripTrackingPolicy.arrivalDate(departure: departure, arrival: arrival, serviceDate: selectedDate, gtfsTimeZone: detail?.gtfsTimeZone),
                    delay: showsTracking ? detail?.displayArrivalDelay : nil,
                    expected: showsTracking ? detail?.arrivalPrediction?.value(at: now) : nil)
        }
    }

    private func stopRow(name: String, caption: String, symbol: String, scheduled: String?, scheduledDate: Date?, delay: Int?, expected: Date?) -> some View {
        let cancelled = showsTracking && detail?.displayCancelled == true
        let timeZone = detail?.gtfsTimeZone ?? "Europe/Paris"
        let scheduledClock = detail?.gtfsTimeZone != nil
            ? scheduledDate.map { FavoriteTripDisplay.clock($0, timeZone: timeZone) } ?? "—"
            : FavoriteTripDisplay.clock(scheduled)
        let delayedClock = detail?.gtfsTimeZone != nil
            ? scheduledDate.map { FavoriteTripDisplay.clock($0.addingTimeInterval(Double(delay ?? 0) * 60), timeZone: timeZone) } ?? "—"
            : FavoriteTripDisplay.clock(scheduled, delay: delay)
        let live = expected != nil && !cancelled
        let change = live ? expected.flatMap { value in
            scheduledDate.map {
                FavoriteTripDisplay.displayedDelayMinutes(expected: value, scheduled: $0)
            }
        } : delay
        let color: Color = cancelled ? .red : (change ?? 0) > 0 ? .red : (change ?? 0) < 0 ? .orange : live ? FavoriteTripDisplay.liveColor : .primary
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: caption == "Départ" ? 9 : 17))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                Text(name)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(alignment: .top, spacing: 5) {
                    Text(live ? FavoriteTripDisplay.clock(expected!, timeZone: timeZone) : delayedClock)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(color)
                        .strikethrough(cancelled)
                    if live {
                        NaolibRealtimeIcon(tint: FavoriteTripDisplay.realtimeTint, animated: !reduceMotion, lineWidth: 1.6)
                            .frame(width: 11, height: 11)
                            .accessibilityLabel("Horaire en temps réel")
                    }
                }
                if let change, change != 0, !cancelled {
                    Text(scheduledClock)
                        .font(.caption.monospacedDigit())
                        .strikethrough()
                        .foregroundStyle(.secondary)
                    Text("\(change > 0 ? "+" : "")\(change) min")
                        .font(.caption.weight(.semibold)).foregroundStyle(color)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
    }

    private func trackingStatus(now: Date) -> some View {
        let tracking = detail?.tracking
        let live = FavoriteTripTrackingPolicy.isFresh(tracking?.observedAt, now: now, maxAge: tracking?.maxAge ?? 120) ? tracking : nil
        let predictedDeparture = detail?.departurePrediction?.value(at: now)
        let fresh = live != nil || predictedDeparture != nil || detail?.arrivalPrediction?.value(at: now) != nil
        let cancelled = detail?.displayCancelled == true
        let title: String
        let subtitle: String
        let symbol: String
        let tint: Color
        if cancelled {
            title = "Trajet annulé ou arrêt non desservi"
            subtitle = "Vérifiez les autres départs de votre ligne."
            symbol = "exclamationmark.triangle.fill"
            tint = .red
        } else if let notice = detail?.scheduleNotice, detail?.gtfsScheduleConfirmed == false {
            title = "Horaires enregistrés"
            subtitle = notice
            symbol = "exclamationmark.circle"
            tint = .secondary
        } else if fresh && IDFMTransportSource.matches(trip.networkId) {
            title = "Horaires en temps réel"
            subtitle = "Prévisions Île-de-France Mobilités."
            symbol = "dot.radiowaves.left.and.right"
            tint = FavoriteTripDisplay.liveColor
        } else if IDFMTransportSource.matches(trip.networkId) {
            title = "Horaires théoriques"
            subtitle = detail?.scheduleNotice ?? "Prévisions temps réel indisponibles pour ce trajet."
            symbol = "clock"
            tint = .secondary
        } else if fresh {
            symbol = "bus.fill"
            tint = FavoriteTripDisplay.liveColor
            if live?.passedDeparture == true {
                title = "Le bus a déjà passé votre arrêt"
                subtitle = "Consultez les prochains départs."
            } else if let arrival = predictedDeparture, arrival.timeIntervalSince(now) >= -60 {
                let minutes = max(0, Int(ceil(arrival.timeIntervalSince(now) / 60)))
                title = minutes == 0 ? "Votre bus arrive" : "Votre bus arrive dans \(minutes) min"
                if let count = live?.stopsBeforeDeparture, count > 0 {
                    subtitle = "Encore \(count) arrêt\(count > 1 ? "s" : "") avant votre départ."
                } else { subtitle = "À votre arrêt de départ." }
            } else if let stops = live?.stopsBeforeDeparture {
                title = stops == 0 ? "Le bus est à votre arrêt" : "Votre bus est à \(stops) arrêt\(stops > 1 ? "s" : "")"
                subtitle = "Suivi en direct de votre bus."
            } else {
                title = "Le suivi de votre bus est disponible"
                subtitle = "Son heure d’arrivée n’est pas encore connue."
            }
        } else {
            symbol = "clock"
            tint = .secondary
            if FavoriteTripDisplay.hasEnded(trip, detail: detail, date: selectedDate, now: now) {
                title = "Horaire de ce trajet passé"
                subtitle = "Retrouvez-le lors du prochain jour choisi."
            } else if tracking != nil {
                title = "Horaires prévus"
                subtitle = "Le suivi est momentanément indisponible."
            } else {
                title = "Horaires prévus"
                subtitle = "Le suivi s’affichera dès qu’il sera disponible."
            }
        }
        return VStack(alignment: .leading, spacing: 5) {
            Label {
                Text(title)
            } icon: {
                if fresh && !cancelled {
                    NaolibRealtimeIcon(tint: tint, animated: !reduceMotion, lineWidth: 2)
                        .frame(width: 17, height: 17).accessibilityHidden(true)
                } else { Image(systemName: symbol) }
            }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let stamp = predictedDeparture != nil ? detail?.departurePrediction?.updatedAt : live?.observedAt {
                Text("Mis à jour \(stamp, style: .relative)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let manual = detail?.manualStatus {
                Text(manual).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

private enum FavoriteTripDisplay {
    static let realtimeTint = Color(red: 231.0 / 255, green: 165.0 / 255, blue: 0)

    static func clock(_ date: Date, timeZone: String = "Europe/Paris") -> String {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: timeZone) else { return "—" }
        calendar.timeZone = zone
        return String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }

    static func displayedDelayMinutes(expected: Date, scheduled: Date) -> Int {
        // HH:mm hides seconds; compare those same minute boundaries for the badge.
        // Keep the full dates so an arrival after midnight retains its day offset.
        Int(floor(expected.timeIntervalSince1970 / 60) - floor(scheduled.timeIntervalSince1970 / 60))
    }

    static var liveColor: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? .systemGreen : UIColor(red: 0.08, green: 0.42, blue: 0.23, alpha: 1)
        })
    }

    static func weekdays(_ days: [Int]) -> String {
        let selected = Set(days)
        if selected.isEmpty { return "En pause" }
        if selected == Set(1...7) { return "Tous les jours" }
        if selected == Set(1...5) { return "Du lundi au vendredi" }
        if selected == Set([6, 7]) { return "Le week-end" }
        let names = ["Lun.", "Mar.", "Mer.", "Jeu.", "Ven.", "Sam.", "Dim."]
        return (1...7).filter(selected.contains).map { names[$0 - 1] }.joined(separator: " · ")
    }

    static func hasEnded(_ trip: FavoriteTrip, detail: FavoriteTripDetail?, date: Date, now: Date = Date()) -> Bool {
        guard let arrival = FavoriteTripTrackingPolicy.arrivalDate(
            departure: detail?.effectiveDepartureTime ?? trip.scheduledDepartureTime,
            arrival: detail?.effectiveArrivalTime ?? trip.scheduledArrivalTime, serviceDate: date, gtfsTimeZone: detail?.gtfsTimeZone
        ) else { return false }
        return arrival < now
    }

    static func clock(_ value: String?, delay: Int? = nil) -> String {
        guard let minutes = FavoriteTripTrackingPolicy.clockMinutes(value) else { return "—" }
        let total = ((minutes + (delay ?? 0)) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

@MainActor
private final class MyTripsViewModel: ObservableObject {
    @Published var favoriteTrips: [FavoriteTrip] = []
    @Published var tripDetails: [String: FavoriteTripDetail] = [:]
    @Published var tripsRunningOnDate: [String: Bool] = [:]
    @Published var isLoading = false
    @Published var isCheckingCalendar = false
    @Published var errorMessage: String?
    @Published var removingTripIDs: Set<String> = []

    private var hasLoaded = false
    private var loadedUserId: String?
    private var detailsDate: String?
    private var trackingEnabled = false
    private var trackingServiceDate = Date()
    private var isLoadingData = false
    private var lastFavoritesLoad: Date?
    private var lastRealtimeRefresh: Date?
    private var trackingGeneration = 0
    private var isRefreshingRealtime = false
    private var calendarRequest = 0
    private var calendarCache: [String: (at: Date, values: [String: Bool])] = [:]
    private var manualStatusCache: [String: FavoriteTripManualStatus] = [:]
    private var citywayTasks: [String: Task<Void, Never>] = [:]
    private var citywayTaskTokens: [String: UUID] = [:]
    private var citywayPayloads: [String: CitywaySDHVehiclePayload] = [:]

    /// Trips filtered to those running on the selected date, sorted by departure time
    /// (passed trips pushed to bottom). Trips not yet checked (`nil`) are shown.
    func sortedTrips(for date: Date) -> [FavoriteTrip] {
        let now = Date()
        return favoriteTrips
            .filter { $0.effectiveAlertPreferences.runsOnSelectedWeekday(date) && tripsRunningOnDate[$0.id] != false }
            .sorted { a, b in
                let lhs = tripDetails[a.id], rhs = tripDetails[b.id]
                let passedA = FavoriteTripTrackingPolicy.arrivalDate(departure: lhs?.effectiveDepartureTime, arrival: lhs?.effectiveArrivalTime, serviceDate: date, gtfsTimeZone: lhs?.gtfsTimeZone).map { $0 < now } ?? false
                let passedB = FavoriteTripTrackingPolicy.arrivalDate(departure: rhs?.effectiveDepartureTime, arrival: rhs?.effectiveArrivalTime, serviceDate: date, gtfsTimeZone: rhs?.gtfsTimeZone).map { $0 < now } ?? false
                if passedA != passedB { return !passedA }
                let depA = FavoriteTripTrackingPolicy.scheduledDate(lhs?.effectiveDepartureTime, serviceDate: date, gtfsTimeZone: lhs?.gtfsTimeZone) ?? .distantFuture
                let depB = FavoriteTripTrackingPolicy.scheduledDate(rhs?.effectiveDepartureTime, serviceDate: date, gtfsTimeZone: rhs?.gtfsTimeZone) ?? .distantFuture
                if depA != depB { return depA < depB }
                return a.id < b.id
            }
    }

    func invalidateFavorites() {
        hasLoaded = false
        calendarCache = [:]
        calendarRequest &+= 1
        isCheckingCalendar = false
    }

    func invalidatePublishedGTFS(networkId: String?) {
        let affected = Set(favoriteTrips.filter {
            GTFSAppSource.isEnabled(networkId: $0.networkId) && (networkId == nil || $0.networkId == networkId)
        }.map(\.id))
        guard !affected.isEmpty else { return }
        tripDetails = tripDetails.filter { !affected.contains($0.key) }
        tripsRunningOnDate = tripsRunningOnDate.filter { !affected.contains($0.key) }
        invalidateFavorites()
        lastFavoritesLoad = nil
    }

    /// La tâche SwiftUI est annulée quand l’onglet, le compte, le jour ou la scène change.
    func monitor(for date: Date) async {
        trackingGeneration &+= 1
        let generation = trackingGeneration
        lastRealtimeRefresh = nil
        trackingEnabled = true
        trackingServiceDate = date
        defer { if generation == trackingGeneration { stopTracking() } }
        while !Task.isCancelled {
            await refreshRealtime(for: date)
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { return }
        }
    }

    func stopTracking() {
        trackingEnabled = false
        trackingGeneration &+= 1
        for task in citywayTasks.values { task.cancel() }
        citywayTasks = [:]
        citywayTaskTokens = [:]
        citywayPayloads = [:]
    }

    /// Un appel par réseau, seulement dans la fenêtre utile. Aucun historique de positions écrit.
    func refreshRealtime(for date: Date) async {
        guard trackingEnabled, !isRefreshingRealtime, !Task.isCancelled else { return }
        let now = Date()
        if let lastRealtimeRefresh, now.timeIntervalSince(lastRealtimeRefresh) < 20 { return }
        lastRealtimeRefresh = now
        let activeTrips = favoriteTrips.filter { trip in
            if IDFMTransportSource.matches(trip.networkId), tripDetails[trip.id]?.gtfsScheduleConfirmed == nil,
               let native = IDFMGTFSNativeSchedule.parseFavoriteID(trip.tripId) {
                // No scheduled time is invented to make an expected-only
                // course eligible for updates. Its saved operating day owns it.
                return native.serviceDay == IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: date)
                    && native.serviceDay == IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: now)
                    && trip.effectiveAlertPreferences.runsOnSelectedWeekday(date)
            }
            return trip.effectiveAlertPreferences.runsOnSelectedWeekday(date)
                && FavoriteTripTrackingPolicy.isNearTrip(
                    departure: tripDetails[trip.id]?.effectiveDepartureTime ?? trip.scheduledDepartureTime,
                    arrival: tripDetails[trip.id]?.effectiveArrivalTime ?? trip.scheduledArrivalTime,
                    serviceDate: date,
                    now: now, gtfsTimeZone: tripDetails[trip.id]?.gtfsTimeZone
                )
        }
        await syncCitywaySubscriptions(for: activeTrips)
        guard !activeTrips.isEmpty, trackingEnabled, !Task.isCancelled else { return }
        isRefreshingRealtime = true
        defer { isRefreshingRealtime = false }
        let generation = trackingGeneration
        let userId = loadedUserId
        let isoDate = DateFormatter.shortDate.string(from: date)
        let byNetwork = Dictionary(grouping: activeTrips, by: \.networkId)
        let details = tripDetails
        let cache = manualStatusCache
        let batches = await withTaskGroup(of: FavoriteTripNetworkUpdate.self) { group in
            for (networkId, trips) in byNetwork {
                group.addTask { [weak self] in
                    await Self.fetchNetworkUpdate(
                        networkId: networkId, trips: trips, details: details,
                        isoDate: isoDate, serviceDate: date, cachedManual: cache[networkId + "|" + isoDate],
                        onIDFMUpdate: { [weak self] routeId, forecasts in
                            await self?.receiveIDFMPrimPredictions(forecasts, routeId: routeId,
                                trips: trips, requestedDetails: details, date: date, isoDate: isoDate,
                                generation: generation, userId: userId)
                        }
                    )
                }
            }
            var values: [FavoriteTripNetworkUpdate] = []
            for await batch in group { values.append(batch) }
            return values
        }
        guard !Task.isCancelled, trackingEnabled, generation == trackingGeneration else { return }
        for batch in batches {
            manualStatusCache[batch.networkId + "|" + isoDate] = batch.manual
            if batch.manualFailed {
                errorMessage = "Certaines informations de circulation sont indisponibles. Les horaires enregistrés restent accessibles."
            }
            for trip in byNetwork[batch.networkId] ?? [] {
                guard var detail = tripDetails[trip.id] else { continue }
                if IDFMTransportSource.matches(trip.networkId), detail.gtfsScheduleConfirmed == nil {
                    // IDFM has already published each fresh route/provider result.
                    // A slower network finishing must not clear those predictions.
                    continue
                }
                detail = detail.withoutRealtime(keepingPredictionsAt: now)
                let aliases = detail.gtfsScheduleConfirmed != nil ? [trip.tripId, detail.resolvedTripId].compactMap { $0 }
                    : [trip.tripId, detail.resolvedTripId, detail.citywayJourneyId.map(String.init)].compactMap { $0 }
                let recentManual = batch.manual.flatMap { batch.manualFailed || now.timeIntervalSince($0.fetchedAt) < 300 ? $0 : nil }
                let cancelled = recentManual?.cancelled.contains { row in aliases.contains(row.tripId) } == true
                let suppressed = recentManual?.suppressed.contains { row in
                    aliases.contains { id in
                        row.matches(tripId: id, stopId: detail.resolvedDepartureStopId ?? trip.departureStopId, sequence: detail.departureStopSequence)
                            || row.matches(tripId: id, stopId: detail.resolvedArrivalStopId ?? trip.arrivalStopId, sequence: detail.arrivalStopSequence)
                    }
                } == true
                let manualDelay = recentManual?.delayed.first { row in aliases.contains(row.tripId) }
                if cancelled || suppressed {
                    detail.isCancelled = true
                    detail.manualStatus = suppressed ? "Arrêt non desservi signalé par le réseau" : "Suppression signalée par le réseau"
                } else if let manualDelay {
                    detail.departureDelayMinutes = manualDelay.delayMinutes
                    detail.arrivalDelayMinutes = manualDelay.delayMinutes
                    detail.manualStatus = "Retard signalé par le réseau : \(manualDelay.delayMinutes) min"
                }
                if detail.manualStatus != nil {
                    detail.departurePrediction = nil
                    detail.arrivalPrediction = nil
                }

                if !cancelled && !suppressed && detail.gtfsScheduleConfirmed != false {
                    let realtime = detail.gtfsScheduleConfirmed == true ? batch.snapshots[detail.resolvedTripId ?? trip.tripId]
                        : Self.snapshot(for: detail.resolvedTripId ?? trip.tripId, in: batch.snapshots)
                    if let snap = realtime, snap.isFresh(at: now) {
                        let maxAge = snap.expiresAt.flatMap { expiry in snap.observedAt.map { min(120, max(0, expiry.timeIntervalSince($0))) } } ?? 120
                        detail.tracking = FavoriteTripTrackingInfo(source: snap.sourceName ?? "Temps réel", observedAt: snap.observedAt, maxAge: maxAge)
                        if FavoriteTripTrackingPolicy.isFresh(snap.observedAt, now: now, maxAge: maxAge) {
                            detail.forecastUpdatedAt = snap.observedAt
                            detail.forecastValidUntil = snap.expiresAt
                            detail.isCancelled = snap.tripCanceled || snap.isStopSkipped(stopId: detail.resolvedDepartureStopId, stopSequence: detail.departureStopSequence, strictIdentifiers: true)
                                || snap.isStopSkipped(stopId: detail.resolvedArrivalStopId, stopSequence: detail.arrivalStopSequence, strictIdentifiers: true)
                            if manualDelay == nil {
                                detail.departureDelayMinutes = snap.stopOnlyDelayMinutes(stopId: detail.resolvedDepartureStopId, stopSequence: detail.departureStopSequence, strictIdentifiers: true)
                                detail.arrivalDelayMinutes = snap.arrivalOnlyDelayMinutes(stopId: detail.resolvedArrivalStopId, stopSequence: detail.arrivalStopSequence, strictIdentifiers: true)
                            }
                            if manualDelay == nil, let delay = detail.departureDelayMinutes, let scheduled = FavoriteTripTrackingPolicy.scheduledDate(detail.departureTime, serviceDate: date, gtfsTimeZone: detail.gtfsTimeZone) {
                                detail.tracking?.expectedDeparture = scheduled.addingTimeInterval(Double(delay) * 60)
                                if let expected = detail.tracking?.expectedDeparture, let stamp = snap.observedAt {
                                    detail.departurePrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: stamp, validUntil: snap.expiresAt)
                                }
                            }
                            if manualDelay == nil, let delay = detail.arrivalDelayMinutes, let scheduled = FavoriteTripTrackingPolicy.arrivalDate(departure: detail.departureTime, arrival: detail.arrivalTime, serviceDate: date, gtfsTimeZone: detail.gtfsTimeZone), let stamp = snap.observedAt {
                                detail.arrivalPrediction = FavoriteTripPrediction(expectedDate: scheduled.addingTimeInterval(Double(delay) * 60), updatedAt: stamp, validUntil: snap.expiresAt)
                            }
                        }
                    }
                    let candidates = detail.gtfsScheduleConfirmed == true
                        ? batch.vehicles.filter { $0.tripId == (detail.resolvedTripId ?? trip.tripId) && (trip.routeId == nil || $0.routeId == trip.routeId) }
                        : batch.vehicles
                    if let vehicle = Self.vehicle(for: detail.resolvedTripId ?? trip.tripId, routeId: trip.routeId, in: candidates),
                       let stamp = ActiveVehiclePosition.dateFromRealtimeTimestamp(vehicle.timestamp),
                       FavoriteTripTrackingPolicy.isFresh(stamp, now: now) {
                        let servedStops = detail.stopTimes.filter { row in
                            realtime?.isStopSkipped(stopId: row.stopId, stopSequence: row.stopSequence, strictIdentifiers: true) != true
                        }
                        let progress = FavoriteTripTrackingPolicy.progress(
                            sequences: servedStops.compactMap(\.stopSequence),
                            currentSequence: Self.matchedVehicleSequence(vehicle, stops: servedStops),
                            departureSequence: detail.departureStopSequence,
                            status: vehicle.currentStatus
                        )
                        if !FavoriteTripTrackingPolicy.isFresh(detail.tracking?.observedAt, now: now) {
                            detail.tracking = FavoriteTripTrackingInfo(source: "GPS réseau", observedAt: stamp)
                        }
                        detail.tracking?.stopsBeforeDeparture = progress?.remaining
                        detail.tracking?.passedDeparture = progress?.passed ?? false
                    }
                    if let payload = citywayPayloads[trip.id] {
                        Self.applyCityway(payload, to: &detail, trip: trip, date: date)
                    }
                    if let routeID = trip.routeId, let forecasts = batch.citywayPredictions[routeID] {
                        Self.applyCitywayPredictions(forecasts, to: &detail, trip: trip, date: date)
                    }
                    // Une position GPS admin ne fournit pas à elle seule une ETA ou un index d’arrêt.
                    if let gps = batch.adminPositions.first(where: { aliases.contains($0.tripId) || ($0.citywayTripId != nil && $0.citywayTripId == detail.citywayJourneyId) }),
                       FavoriteTripTrackingPolicy.isFresh(gps.updatedAt, now: now, maxAge: 25) {
                        detail.tracking = FavoriteTripTrackingInfo(source: "GPS conducteur", observedAt: gps.updatedAt, maxAge: 25)
                        // La position admin n'efface pas une prévision opérateur
                        // fraîche de la même course, dont l'horodatage reste séparé.
                    }
                }
                if FavoriteTripTrackingPolicy.isFresh(detail.tracking?.observedAt, now: now, maxAge: detail.tracking?.maxAge ?? 120)
                    || detail.departurePrediction?.value(at: now) != nil {
                    // Un flux frais rattaché exactement à cette course confirme
                    // sa circulation même si le calendrier GTFS est en retard.
                    tripsRunningOnDate[trip.id] = true
                }
                tripDetails[trip.id] = detail
            }
        }
    }

    private nonisolated static func fetchNetworkUpdate(
        networkId: String, trips: [FavoriteTrip], details: [String: FavoriteTripDetail],
        isoDate: String, serviceDate: Date, cachedManual: FavoriteTripManualStatus?,
        onIDFMUpdate: (@Sendable (String, FavoriteTripIDFMRealtimeBatch) async -> Void)? = nil
    ) async -> FavoriteTripNetworkUpdate {
        let published: Bool
        do { published = try await GTFSAppSource.resolve(networkId: networkId) }
        catch {
            return FavoriteTripNetworkUpdate(networkId: networkId, snapshots: [:], vehicles: [],
                adminPositions: [], manual: cachedManual, manualFailed: true)
        }
        if IDFMTransportSource.matches(networkId), !published {
            let forecasts = await fetchIDFMPrimPredictions(trips: trips, details: details, date: serviceDate,
                                                        onUpdate: onIDFMUpdate)
            return FavoriteTripNetworkUpdate(networkId: networkId, snapshots: [:], vehicles: [],
                adminPositions: [], manual: nil, manualFailed: false, idfmPredictions: forecasts)
        }
        var scheduled: [String: [StopTimeEntry]] = [:]
        for trip in trips {
            if let detail = details[trip.id], detail.gtfsScheduleConfirmed != false {
                scheduled[detail.resolvedTripId ?? trip.tripId] = detail.stopTimes
            }
        }
        let timeZone = published ? details.values.first(where: { $0.route?.networkId == networkId && $0.gtfsScheduleConfirmed == true })?.gtfsTimeZone : nil
        let routeIDs = Set(trips.compactMap(\.routeId))
        async let snapshots = VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId,
            scheduledStopTimesByTripId: scheduled, serviceDate: serviceDate, strictIdentifiers: true,
            serviceTimeZone: timeZone, routeId: routeIDs.count == 1 ? routeIDs.first : nil)
        async let vehicles: [ActiveVehiclePosition] = published && IDFMTransportSource.matches(networkId) ? [] : VehicleRealtimeService.fetchVehiclePositions(networkId: networkId, strictIdentifiers: true)
        async let cityway = fetchCitywayPredictions(trips: trips, details: details, date: serviceDate)
        async let admin: [FavoriteTripAdminPosition] = (try? await SupabaseService.shared.fetch(
            from: "admin_trip_live_gps",
            query: ["network_id": "eq.\(networkId)", "service_date": "eq.\(isoDate)", "is_active": "eq.true"],
            select: "trip_id,cityway_trip_id,updated_at",
            limit: 100
        )) ?? []
        var manual = cachedManual
        var manualFailed = false
        if cachedManual == nil || Date().timeIntervalSince(cachedManual!.fetchedAt) >= 120 {
            do {
                async let cancelled: [CancelledTrip] = SupabaseService.shared.fetch(
                    from: "cancelled_trips",
                    query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(isoDate)"],
                    select: "trip_id,reason"
                )
                async let delayed: [DelayedTrip] = SupabaseService.shared.fetch(
                    from: "delayed_trips",
                    query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(isoDate)"],
                    select: "trip_id,delay_minutes,reason"
                )
                async let suppressed: [FavoriteTripSuppressedStop] = SupabaseService.shared.fetch(
                    from: "manual_stop_suppressions",
                    query: ["network_id": "eq.\(networkId)", "date_from": "lte.\(isoDate)", "date_to": "gte.\(isoDate)"],
                    select: "trip_id,stop_id,stop_sequence"
                )
                manual = try await FavoriteTripManualStatus(fetchedAt: Date(), cancelled: cancelled, delayed: delayed, suppressed: suppressed)
            } catch { manualFailed = true }
        }
        return await FavoriteTripNetworkUpdate(networkId: networkId, snapshots: snapshots, vehicles: vehicles, adminPositions: admin, manual: manual, manualFailed: manualFailed, citywayPredictions: cityway)
    }

    private nonisolated static func fetchCitywayPredictions(
        trips: [FavoriteTrip], details: [String: FavoriteTripDetail], date: Date
    ) async -> [String: FavoriteTripCitywayRealtimeBatch] {
        var routes: [String: BusRoute] = [:]
        for trip in trips {
            if let detail = details[trip.id], detail.gtfsScheduleConfirmed == nil, detail.citywayJourneyId != nil, let route = detail.route {
                routes[route.routeId] = route
            }
        }
        return await withTaskGroup(of: (String, FavoriteTripCitywayRealtimeBatch?).self) { group in
            for (id, route) in routes {
                group.addTask { (id, try? await FavoriteTripRealtimeService.shared.citywayPredictions(route: route, date: date)) }
            }
            var result: [String: FavoriteTripCitywayRealtimeBatch] = [:]
            for await (id, batch) in group { result[id] = batch }
            return result
        }
    }

    private nonisolated static func fetchIDFMPrimPredictions(
        trips: [FavoriteTrip], details: [String: FavoriteTripDetail], date: Date,
        onUpdate: (@Sendable (String, FavoriteTripIDFMRealtimeBatch) async -> Void)? = nil
    ) async -> [String: FavoriteTripIDFMRealtimeBatch] {
        var routes: [String: BusRoute] = [:]
        var journeys: [String: Set<Int>] = [:]
        var nativeRoutes = Set<String>()
        for trip in trips {
            if IDFMTransportSource.matches(trip.networkId),
               IDFMGTFSNativeSchedule.parseFavoriteID(trip.tripId) != nil, let routeId = trip.routeId {
                nativeRoutes.insert(routeId)
                continue
            }
            guard IDFMTransportSource.matches(trip.networkId),
                  let detail = details[trip.id], let journey = detail.citywayJourneyId,
                  let route = detail.route else { continue }
            routes[route.routeId] = route
            journeys[route.routeId, default: []].insert(journey)
        }
        return await withTaskGroup(of: (String, FavoriteTripIDFMRealtimeBatch?).self) { group in
            for id in nativeRoutes {
                group.addTask { (id, try? await FavoriteTripIDFMRealtimeService.nativePredictions(routeId: id)) }
            }
            for (id, route) in routes {
                let preferredTripIDs = journeys[id] ?? []
                group.addTask { (id, try? await FavoriteTripIDFMRealtimeService.predictions(
                    route: route, date: date, preferredTripIDs: preferredTripIDs, onUpdate: { batch in
                        guard !Task.isCancelled else { return }
                        await onUpdate?(id, batch)
                    })) }
            }
            var result: [String: FavoriteTripIDFMRealtimeBatch] = [:]
            for await (id, batch) in group {
                result[id] = batch
                if !Task.isCancelled, let batch { await onUpdate?(id, batch) }
            }
            return result
        }
    }

    private func receiveIDFMPrimPredictions(
        _ batch: FavoriteTripIDFMRealtimeBatch, routeId: String, trips: [FavoriteTrip],
        requestedDetails: [String: FavoriteTripDetail], date: Date, isoDate: String,
        generation: Int, userId: String?
    ) {
        guard !Task.isCancelled, trackingEnabled, generation == trackingGeneration,
              let userId, loadedUserId == userId, AuthStore.shared.currentUser?.id == userId,
              detailsDate == isoDate, DateFormatter.shortDate.string(from: trackingServiceDate) == isoDate,
              batch.snapshot.isFresh() else { return }
        for requestedTrip in trips where requestedTrip.routeId == routeId {
            guard let trip = favoriteTrips.first(where: { $0.id == requestedTrip.id }),
                  IDFMTransportSource.matches(trip.networkId), trip.networkId == requestedTrip.networkId,
                  trip.routeId == requestedTrip.routeId, trip.directionId == requestedTrip.directionId,
                  trip.tripId == requestedTrip.tripId, trip.citywayVjourneyId == requestedTrip.citywayVjourneyId,
                  trip.departureStopId == requestedTrip.departureStopId,
                  trip.arrivalStopId == requestedTrip.arrivalStopId,
                  trip.scheduledDepartureTime == requestedTrip.scheduledDepartureTime,
                  trip.scheduledArrivalTime == requestedTrip.scheduledArrivalTime,
                  let requested = requestedDetails[trip.id], var detail = tripDetails[trip.id],
                  detail.gtfsScheduleConfirmed == nil,
                  detail.citywayJourneyId == requested.citywayJourneyId,
                  detail.departureTime == requested.departureTime, detail.arrivalTime == requested.arrivalTime,
                  detail.departureStopSequence == requested.departureStopSequence,
                  detail.arrivalStopSequence == requested.arrivalStopSequence else { continue }
            if IDFMGTFSNativeSchedule.parseFavoriteID(trip.tripId) != nil {
                Self.applyIDFMNativePredictions(batch, to: &detail, trip: trip, date: date)
            } else {
                Self.applyIDFMPrimPredictions(batch, to: &detail, trip: trip, date: date)
            }
            if detail.departurePrediction?.value() != nil || detail.arrivalPrediction?.value() != nil {
                tripsRunningOnDate[trip.id] = true
            }
            tripDetails[trip.id] = detail
        }
    }

    private nonisolated static func applyIDFMNativePredictions(
        _ batch: FavoriteTripIDFMRealtimeBatch, to detail: inout FavoriteTripDetail,
        trip: FavoriteTrip, date: Date, at now: Date = Date()
    ) {
        guard IDFMTransportSource.matches(trip.networkId), let routeId = trip.routeId,
              let segment = FavoriteTripIDFMNativeRealtime.segment(snapshot: batch.snapshot, routeId: routeId,
                favoriteID: trip.tripId, departureStopID: trip.departureStopId, arrivalStopID: trip.arrivalStopId,
                serviceDate: date, at: now) else { return }
        func prediction(_ call: IDFMPrimCall, expected: Date) -> FavoriteTripPrediction? {
            guard let stamp = call.realtimeFreshnessDate, let expiry = call.realtimeValidUntil else { return nil }
            return FavoriteTripPrediction(expectedDate: expected, updatedAt: stamp,
                                          validUntil: min(expiry, batch.snapshot.expiresAt))
        }
        if let call = segment.departure, let expected = call.expectedDeparture ?? call.expectedArrival,
           let updated = prediction(call, expected: expected),
           detail.departurePrediction?.value(at: now) == nil || updated.updatedAt >= detail.departurePrediction!.updatedAt {
            detail.departurePrediction = updated
            let aimed = call.expectedDeparture != nil ? call.aimedDeparture : call.aimedArrival
            detail.departureDelayMinutes = aimed.flatMap { CitywayScheduleCell.delayMinutes(aimed: $0, expected: expected) }
        }
        if let call = segment.arrival, let expected = call.expectedArrival ?? call.expectedDeparture,
           let updated = prediction(call, expected: expected),
           detail.arrivalPrediction?.value(at: now) == nil || updated.updatedAt >= detail.arrivalPrediction!.updatedAt {
            detail.arrivalPrediction = updated
            let aimed = call.expectedArrival != nil ? call.aimedArrival : call.aimedDeparture
            detail.arrivalDelayMinutes = aimed.flatMap { CitywayScheduleCell.delayMinutes(aimed: $0, expected: expected) }
        }
        let valid = [detail.departurePrediction, detail.arrivalPrediction].compactMap { $0 }.filter { $0.value(at: now) != nil }
        if !valid.isEmpty {
            detail.forecastUpdatedAt = valid.map(\.updatedAt).min()
            detail.forecastValidUntil = valid.compactMap(\.validUntil).min()
            detail.scheduleNotice = nil
            detail.isCancelled = false
            detail.tracking = nil
        }
    }

    private nonisolated static func applyIDFMPrimPredictions(
        _ batch: FavoriteTripIDFMRealtimeBatch, to detail: inout FavoriteTripDetail,
        trip: FavoriteTrip, date: Date
    ) {
        let now = Date()
        guard IDFMTransportSource.matches(trip.networkId), let journey = detail.citywayJourneyId,
              batch.snapshot.isFresh(at: now) else { return }
        let departureDate = FavoriteTripTrackingPolicy.scheduledDate(detail.departureTime, serviceDate: date, gtfsTimeZone: detail.gtfsTimeZone)
        let arrivalDate = FavoriteTripTrackingPolicy.arrivalDate(departure: detail.departureTime,
                                                                arrival: detail.arrivalTime, serviceDate: date, gtfsTimeZone: detail.gtfsTimeZone)
        let departure = batch.call(journeyID: journey, directionId: trip.directionId,
            stopID: trip.departureStopId, stopOrder: detail.departureStopSequence,
            aimedDate: departureDate, isArrival: false, at: now)
        let arrival = batch.call(journeyID: journey, directionId: trip.directionId,
            stopID: trip.arrivalStopId, stopOrder: detail.arrivalStopSequence,
            aimedDate: arrivalDate, isArrival: true, at: now)
        guard departure != nil || arrival != nil else { return }
        let stamps = [departure?.realtimeFreshnessDate, arrival?.realtimeFreshnessDate].compactMap { $0 }
        let latestKnownStamp = [detail.forecastUpdatedAt, detail.departurePrediction?.updatedAt,
                                detail.arrivalPrediction?.updatedAt].compactMap { $0 }.max()
        let hasFreshState = detail.displayCancelled || detail.departurePrediction?.value(at: now) != nil
            || detail.arrivalPrediction?.value(at: now) != nil
        // Progressive providers can finish out of order. Keep a newer, still
        // valid prediction until the same endpoint receives a fresher update.
        if !hasFreshState || latestKnownStamp == nil || (stamps.max() ?? .distantPast) >= latestKnownStamp! {
            detail.forecastUpdatedAt = stamps.min()
            let sourceExpiry = [departure?.realtimeValidUntil, arrival?.realtimeValidUntil].compactMap { $0 }.min()
            detail.forecastValidUntil = min(batch.snapshot.expiresAt, sourceExpiry ?? batch.snapshot.expiresAt)
            detail.isCancelled = departure?.isCancelled == true || arrival?.isCancelled == true
            if detail.isCancelled {
                detail.departurePrediction = nil
                detail.arrivalPrediction = nil
                detail.departureDelayMinutes = nil
                detail.arrivalDelayMinutes = nil
            }
        }
        guard !detail.displayCancelled else { return }
        if let departure, let expected = departure.expectedDeparture, let stamp = departure.realtimeFreshnessDate,
           departure.isCancelled != true,
           detail.departurePrediction?.value(at: now) == nil || stamp >= detail.departurePrediction!.updatedAt {
            detail.departurePrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: stamp,
                validUntil: min(batch.snapshot.expiresAt, departure.realtimeValidUntil ?? batch.snapshot.expiresAt))
            if let aimed = departureDate ?? departure.aimedDeparture {
                detail.departureDelayMinutes = CitywayScheduleCell.delayMinutes(aimed: aimed, expected: expected)
            }
        }
        if let arrival, let expected = arrival.expectedArrival, let stamp = arrival.realtimeFreshnessDate,
           arrival.isCancelled != true,
           detail.arrivalPrediction?.value(at: now) == nil || stamp >= detail.arrivalPrediction!.updatedAt {
            detail.arrivalPrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: stamp,
                validUntil: min(batch.snapshot.expiresAt, arrival.realtimeValidUntil ?? batch.snapshot.expiresAt))
            if let aimed = arrivalDate ?? arrival.aimedArrival {
                detail.arrivalDelayMinutes = CitywayScheduleCell.delayMinutes(aimed: aimed, expected: expected)
            }
        }
    }

    private nonisolated static func applyCitywayPredictions(
        _ batch: FavoriteTripCitywayRealtimeBatch, to detail: inout FavoriteTripDetail,
        trip: FavoriteTrip, date: Date
    ) {
        guard let journey = detail.citywayJourneyId, detail.manualStatus == nil,
              FavoriteTripTrackingPolicy.isFresh(batch.fetchedAt) else { return }
        let departureDate = FavoriteTripTrackingPolicy.scheduledDate(detail.departureTime ?? trip.scheduledDepartureTime, serviceDate: date, gtfsTimeZone: detail.gtfsTimeZone)
        let arrivalDate = FavoriteTripTrackingPolicy.arrivalDate(departure: detail.departureTime ?? trip.scheduledDepartureTime,
            arrival: detail.arrivalTime ?? trip.scheduledArrivalTime, serviceDate: date, gtfsTimeZone: detail.gtfsTimeZone)
        let departure = batch.call(journeyID: journey,
            stopIDs: Set(CitywayScheduleMapStore.cachedCitywayStopIds(networkId: trip.networkId, stopId: trip.departureStopId)),
            stopOrder: detail.citywayDepartureStopSequence, aimedDate: departureDate, stopName: trip.departureStopName)
        let arrival = batch.call(journeyID: journey,
            stopIDs: Set(CitywayScheduleMapStore.cachedCitywayStopIds(networkId: trip.networkId, stopId: trip.arrivalStopId)),
            stopOrder: nil, aimedDate: arrivalDate, stopName: trip.arrivalStopName)
        guard departure != nil || arrival != nil else { return }
        // Une requête HTTP lancée avant un événement SignalR peut se terminer
        // après lui. Elle ne doit pas remplacer une prévision plus récente.
        let latestForecast = [detail.forecastUpdatedAt, detail.departurePrediction?.updatedAt,
                              detail.arrivalPrediction?.updatedAt].compactMap { $0 }.max()
        if latestForecast == nil || batch.fetchedAt >= latestForecast! {
            detail.forecastUpdatedAt = batch.fetchedAt
            if departure?.isCancelled == true || arrival?.isCancelled == true { detail.isCancelled = true }
            else if departure?.isCancelled == false && arrival?.isCancelled == false { detail.isCancelled = false }
        }
        if let departure, let expected = departure.expectedDate,
           detail.departurePrediction.map({ batch.fetchedAt >= $0.updatedAt }) ?? true {
            detail.departurePrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: batch.fetchedAt)
            detail.departureDelayMinutes = Int((expected.timeIntervalSince(departure.aimedDate) / 60).rounded())
        }
        if let arrival, let expected = arrival.expectedDate,
           detail.arrivalPrediction.map({ batch.fetchedAt >= $0.updatedAt }) ?? true {
            detail.arrivalPrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: batch.fetchedAt)
            detail.arrivalDelayMinutes = Int((expected.timeIntervalSince(arrival.aimedDate) / 60).rounded())
        }
    }

    private nonisolated static func snapshot(for tripId: String, in snapshots: [String: TripRealtimeSnapshot]) -> TripRealtimeSnapshot? {
        if let exact = snapshots[tripId] { return exact }
        let matches = snapshots.filter { FavoriteTripRealtimeIdentity.matches($0.key, tripId) }
        return matches.count == 1 ? matches.first?.value : nil
    }

    private nonisolated static func vehicle(for tripId: String, routeId: String?, in vehicles: [ActiveVehiclePosition]) -> ActiveVehiclePosition? {
        let matches = vehicles.filter {
            !$0.isApproximatePosition && FavoriteTripRealtimeIdentity.matches($0.tripId ?? "", tripId)
                && (routeId == nil || FavoriteTripRealtimeIdentity.matches($0.routeId, routeId!))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private nonisolated static func matchedVehicleSequence(_ vehicle: ActiveVehiclePosition, stops: [StopTimeEntry]) -> Int? {
        if let id = vehicle.stopId, !id.isEmpty {
            let matches = stops.filter { $0.stopId.map { FavoriteTripRealtimeIdentity.matches($0, id) } == true }
            if matches.count == 1 { return matches.first?.stopSequence }
            if let sequence = vehicle.stopSequence, let exact = matches.first(where: { $0.stopSequence == sequence }) {
                return exact.stopSequence
            }
            return nil
        }
        return vehicle.stopSequence
    }

    private func syncCitywaySubscriptions(for trips: [FavoriteTrip]) async {
        let byLine = Dictionary(grouping: trips.filter {
            $0.routeId != nil && !IDFMTransportSource.matches($0.networkId)
                && tripDetails[$0.id]?.gtfsScheduleConfirmed == nil
        }, by: { "\($0.networkId)|\($0.routeId!)" })
        for key in Array(citywayTasks.keys) where byLine[key] == nil {
            citywayTasks.removeValue(forKey: key)?.cancel()
            citywayTaskTokens[key] = nil
        }
        let wantedIds = Set(trips.map(\.id))
        citywayPayloads = citywayPayloads.filter { wantedIds.contains($0.key) }
        for (key, lineTrips) in byLine where citywayTasks[key] == nil {
            guard let trip = lineTrips.first else { continue }
            let token = UUID()
            citywayTaskTokens[key] = token
            citywayTasks[key] = Task { [weak self] in
                defer {
                    if self?.citywayTaskTokens[key] == token {
                        self?.citywayTasks[key] = nil
                        self?.citywayTaskTokens[key] = nil
                    }
                }
                guard let line = await CitywaySDHLineResolver.resolve(
                    networkId: trip.networkId, routeShortName: trip.routeShortName ?? trip.routeId ?? "", routeId: trip.routeId ?? ""
                ), !Task.isCancelled else { return }
                let stream = await CitywaySDHLineBroker.shared.subscribe(lineId: line.lineId, baseURL: line.baseURL)
                for await event in stream {
                    guard !Task.isCancelled, let self, self.trackingEnabled else { return }
                    self.receiveCityway(event, networkId: trip.networkId, routeId: trip.routeId)
                }
            }
        }
        if !byLine.isEmpty { await CitywaySDHLineBroker.shared.reviveStaleSessions() }
    }

    private func receiveCityway(_ event: CitywaySDHVehicleEvent, networkId: String, routeId: String?) {
        guard trackingEnabled, let journeyId = event.payload.vJourneyId else { return }
        for trip in favoriteTrips where trip.networkId == networkId && trip.routeId == routeId {
            guard var detail = tripDetails[trip.id], detail.citywayJourneyId == journeyId else { continue }
            switch event {
            case .obsolete:
                citywayPayloads[trip.id] = nil
                if detail.tracking?.source == "Cityway Server R" { detail.tracking = nil }
            case .upsert:
                citywayPayloads[trip.id] = event.payload
                guard detail.manualStatus == nil else { continue }
                Self.applyCityway(event.payload, to: &detail, trip: trip, date: trackingServiceDate)
            }
            if FavoriteTripTrackingPolicy.isFresh(detail.tracking?.observedAt, maxAge: detail.tracking?.maxAge ?? 120) {
                tripsRunningOnDate[trip.id] = true
            }
            tripDetails[trip.id] = detail
        }
    }

    private nonisolated static func applyCityway(_ payload: CitywaySDHVehiclePayload, to detail: inout FavoriteTripDetail, trip: FavoriteTrip, date: Date) {
        guard let journey = detail.citywayJourneyId, payload.vJourneyId == journey,
              let stamp = payload.observedAt,
              FavoriteTripTrackingPolicy.isFresh(stamp) else { return }
        let status = payload.vehicleAtStop == true ? "STOPPED_AT" : "IN_TRANSIT_TO"
        let departure = citywayCall(in: payload.stopTimeList ?? [], stopId: trip.departureStopId, name: trip.departureStopName, clock: detail.departureTime ?? trip.scheduledDepartureTime, networkId: trip.networkId, serviceDate: date)
        let arrival = citywayCall(in: payload.stopTimeList ?? [], stopId: trip.arrivalStopId, name: trip.arrivalStopName, clock: detail.arrivalTime ?? trip.scheduledArrivalTime, networkId: trip.networkId, serviceDate: date)
        var info = FavoriteTripTrackingInfo(source: "Cityway Server R", observedAt: stamp)
        info.expectedDeparture = detail.departurePrediction?.value()
        if detail.manualStatus == nil {
            if departure?.isMonitored != false, let expected = departure?.expectedDate,
               detail.departurePrediction.map({ stamp >= $0.updatedAt }) ?? true {
                info.expectedDeparture = expected
                detail.departurePrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: stamp)
                if let aimed = departure?.aimedDate {
                    detail.departureDelayMinutes = Int((expected.timeIntervalSince(aimed) / 60).rounded())
                }
            }
            if arrival?.isMonitored != false, let expected = arrival?.expectedDate,
               detail.arrivalPrediction.map({ stamp >= $0.updatedAt }) ?? true {
                detail.arrivalPrediction = FavoriteTripPrediction(expectedDate: expected, updatedAt: stamp)
                if let aimed = arrival?.aimedDate {
                    detail.arrivalDelayMinutes = Int((expected.timeIntervalSince(aimed) / 60).rounded())
                }
            }
            if detail.forecastUpdatedAt.map({ stamp >= $0 }) ?? true {
                if departure?.isCancelled == true || arrival?.isCancelled == true {
                    detail.isCancelled = true
                    detail.forecastUpdatedAt = stamp
                } else if departure?.isCancelled == false && arrival?.isCancelled == false {
                    detail.isCancelled = false
                    detail.forecastUpdatedAt = stamp
                }
            }
        }
        // Le nombre provient de la liste complète de la course, jamais de la différence
        // brute entre des StopPointOrder qui peuvent être non consécutifs.
        if !detail.citywayStopTimes.isEmpty, let nextId = payload.nextStop?.stopPointId {
            let candidates = detail.citywayStopTimes.filter { $0.stopId == String(nextId) }
            if candidates.count == 1 {
                let progress = FavoriteTripTrackingPolicy.progress(
                    sequences: detail.citywayStopTimes.compactMap(\.stopSequence),
                    currentSequence: candidates.first?.stopSequence,
                    departureSequence: detail.citywayDepartureStopSequence, status: status
                )
                info.stopsBeforeDeparture = progress?.remaining
                info.passedDeparture = progress?.passed ?? false
            }
        } else if let next = payload.nextStop,
           let nextId = next.stopPointId,
           let gtfsId = CitywayScheduleMapStore.cachedStopId(networkId: trip.networkId, citywayStopId: nextId) {
            let candidates = detail.stopTimes.filter { $0.stopId == gtfsId }
            if candidates.count == 1 {
                let progress = FavoriteTripTrackingPolicy.progress(sequences: detail.stopTimes.compactMap(\.stopSequence), currentSequence: candidates.first?.stopSequence, departureSequence: detail.departureStopSequence, status: status)
                info.stopsBeforeDeparture = progress?.remaining
                info.passedDeparture = progress?.passed ?? false
            }
        }
        if detail.tracking?.observedAt.map({ stamp >= $0 }) ?? true { detail.tracking = info }
    }

    private nonisolated static func citywayCall(in calls: [CitywaySDHStopTime], stopId: String, name: String, clock: String?, networkId: String, serviceDate: Date) -> CitywaySDHStopTime? {
        let ids = Set(CitywayScheduleMapStore.cachedCitywayStopIds(networkId: networkId, stopId: stopId))
        let normalizedName = CitywaySDHTimelineAnchor.normalizeStopName(name)
        let candidates = calls.filter { call in
            if !ids.isEmpty { return call.stopPointId.map { ids.contains($0) } ?? false }
            return !normalizedName.isEmpty && CitywaySDHTimelineAnchor.normalizeStopName(call.stopPointName ?? "") == normalizedName
        }
        if !ids.isEmpty, candidates.count == 1 { return candidates.first }
        // Sans mapping d'arrêt, un nom seul peut désigner un autre quai ou
        // une seconde visite. Le passage théorique exact est indispensable.
        guard let aimedDate = FavoriteTripTrackingPolicy.scheduledDate(clock, serviceDate: serviceDate) else { return nil }
        let matches = candidates.filter { call in
            guard let aimed = call.aimedDate else { return false }
            return abs(aimed.timeIntervalSince(aimedDate)) < 1
        }
        return matches.count == 1 ? matches.first : nil
    }

    func load(for date: Date, force: Bool = false) async {
        let userId = AuthStore.shared.currentUser?.id
        if userId != loadedUserId {
            stopTracking()
            favoriteTrips = []
            tripDetails = [:]
            tripsRunningOnDate = [:]
            calendarCache = [:]
            manualStatusCache = [:]
            detailsDate = nil
            hasLoaded = false
            loadedUserId = userId
            errorMessage = nil
        }
        guard let userId else { return }
        while isLoadingData {
            do { try await Task.sleep(nanoseconds: 100_000_000) }
            catch { return }
        }
        guard !Task.isCancelled, AuthStore.shared.currentUser?.id == userId else { return }
        let dateKey = DateFormatter.shortDate.string(from: date)
        if detailsDate != dateKey {
            // Un échec sur la nouvelle date ne doit jamais conserver le suivi de la veille.
            stopTracking()
            tripDetails = [:]
            tripsRunningOnDate = [:]
            detailsDate = nil
            calendarRequest &+= 1
            isCheckingCalendar = false
        }
        if hasLoaded && !force && detailsDate == dateKey,
           let lastFavoritesLoad, Date().timeIntervalSince(lastFavoritesLoad) < 120 {
            errorMessage = nil
            return
        }
        isLoadingData = true
        isLoading = favoriteTrips.isEmpty
        defer { isLoading = false; isLoadingData = false }
        do {
            let trips = try await SupabaseService.shared.fetchFavoriteTrips(userId: userId)
            guard !Task.isCancelled, AuthStore.shared.currentUser?.id == userId else { return }
            let keepDetails = detailsDate == dateKey
            let previous = Dictionary(uniqueKeysWithValues: favoriteTrips.map { ($0.id, $0) })
            let missing = trips.filter { trip in
                if force { return true }
                guard keepDetails, tripDetails[trip.id] != nil, let old = previous[trip.id] else { return true }
                return old.routeId != trip.routeId || old.directionId != trip.directionId
                    || old.citywayVjourneyId != trip.citywayVjourneyId
                    || old.scheduledDepartureTime != trip.scheduledDepartureTime
                    || old.scheduledArrivalTime != trip.scheduledArrivalTime
                    || old.tripHeadsign != trip.tripHeadsign
            }
            let details = await loadDetails(for: missing, date: date)
            guard !Task.isCancelled, AuthStore.shared.currentUser?.id == userId else { return }
            favoriteTrips = trips
            let ids = Set(trips.map(\.id))
            tripDetails = keepDetails ? tripDetails.filter { ids.contains($0.key) } : [:]
            tripDetails.merge(details) { _, new in new }
            if force { calendarCache = [:] }
            tripsRunningOnDate = [:]
            detailsDate = dateKey
            hasLoaded = true
            lastFavoritesLoad = Date()
            lastRealtimeRefresh = nil
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, AuthStore.shared.currentUser?.id == userId,
                  !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            // Une ancienne réponse négative du calendrier ne doit pas masquer
            // les favoris pendant une panne de lecture ou d'actualisation.
            tripsRunningOnDate = [:]
            calendarCache = [:]
            errorMessage = favoriteTrips.isEmpty
                ? "Impossible de charger vos trajets. Réessayez en tirant la liste vers le bas."
                : "L’actualisation a échoué. Vos favoris enregistrés restent affichés. Réessayez."
        }
    }

    /// Vérifie pour chaque trajet favori s'il circule à la date donnée (calendrier GTFS).
    func checkCalendar(for date: Date) async {
        guard !favoriteTrips.isEmpty else { return }
        calendarRequest &+= 1
        let request = calendarRequest
        let key = DateFormatter.shortDate.string(from: date)
        if let cached = calendarCache[key], Date().timeIntervalSince(cached.at) < 300 {
            tripsRunningOnDate = cached.values
            isCheckingCalendar = false
            return
        }
        isCheckingCalendar = true
        defer { if request == calendarRequest { isCheckingCalendar = false } }
        let results = await withTaskGroup(of: (String, Bool).self) { group in
            for trip in favoriteTrips where trip.effectiveAlertPreferences.runsOnSelectedWeekday(date) {
                group.addTask { [trip] in
                    let runs = await Self.tripRunsOnDate(trip, date: date)
                    return (trip.id, runs)
                }
            }
            var out: [String: Bool] = [:]
            for await (id, runs) in group { out[id] = runs }
            return out
        }
        guard !Task.isCancelled, request == calendarRequest else { return }
        calendarCache[key] = (Date(), results)
        tripsRunningOnDate = results
    }

    private static func tripRunsOnDate(_ trip: FavoriteTrip, date: Date) async -> Bool {
        do {
            if try await GTFSAppSource.resolve(networkId: trip.networkId) {
                let tripId: String
                if IDFMTransportSource.matches(trip.networkId) {
                    guard let identity = IDFMPublishedGTFSIdentity.trip(trip.tripId) else { return true }
                    if let day = identity.serviceDay, day != GTFSAppSource.serviceDateString(on: date) { return false }
                    tripId = identity.tripId
                } else { tripId = trip.tripId }
                return try await GTFSAppDataService.shared.tripRunsOnDate(
                    networkId: trip.networkId, tripId: tripId, date: date)
            }
        } catch {
            // Missing IDs and unavailable registries are not proof that a saved
            // favorite has stopped running. Keep it visible with its notice.
            return true
        }
        if IDFMTransportSource.matches(trip.networkId) {
            if let native = IDFMGTFSNativeSchedule.parseFavoriteID(trip.tripId) {
                return native.serviceDay == IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: date)
            }
            // Une erreur API garde le favori visible avec ses heures enregistrées.
            return await citywayLineRunsOnDate(for: trip, date: date) ?? true
        }
        let tripId = await resolveStoredTripId(trip, date: date)
        // Seule la présence dans une grille datée confirme une course Cityway.
        // Un ancien favori peut contenir un ID interne de la carte GTFS : son
        // absence dans Cityway ne prouve donc jamais que le trajet ne circule pas.
        if trip.citywayVjourneyId != nil,
           let runs = await citywayLineRunsOnDate(for: trip, date: date) {
            return runs
        }
        // Un favori créé depuis Cityway peut ne pas avoir de `trip_id` GTFS
        // exploitable (ou le GTFS peut être en retard sur la grille publiée).
        // Ne le montrons pas avec `--:--` si Cityway confirme qu'aucune course
        // de la ligne ne circule ce jour-là.
        if await BusScheduleService.shared.supportsStorage(networkId: trip.networkId) {
            if let runs = await BusScheduleService.shared.tripRunsOnDate(
                networkId: trip.networkId,
                tripId: tripId,
                stopId: trip.departureStopId,
                date: date,
                screen: "MyTrips.calendar"
            ) {
                return runs
            }
            return true
        }

        struct TripServiceRow: Decodable { let serviceId: String }
        guard let row: TripServiceRow = try? await SupabaseService.shared.fetch(
            from: "trips",
            query: ["network_id": "eq.\(trip.networkId)", "trip_id": "eq.\(tripId)"],
            select: "service_id",
            limit: 1
        ).first else {
            return await citywayLineRunsOnDate(for: trip, date: date) ?? true
        }

        let serviceId = row.serviceId
        let gtfsDate = gtfsDateString(date)

        // Vérifie les exceptions (calendar_dates)
        struct CalDateRow: Decodable { let exceptionType: Int }
        if let exc: CalDateRow = try? await SupabaseService.shared.fetch(
            from: "calendar_dates",
            query: [
                "network_id": "eq.\(trip.networkId)",
                "service_id": "eq.\(serviceId)",
                "date": "eq.\(gtfsDate)"
            ],
            select: "exception_type",
            limit: 1
        ).first {
            return exc.exceptionType == 1
        }

        // Vérifie le calendrier régulier
        struct CalRow: Decodable {
            let monday: Bool; let tuesday: Bool; let wednesday: Bool
            let thursday: Bool; let friday: Bool; let saturday: Bool; let sunday: Bool
            let startDate: String; let endDate: String
        }
        guard let cal: CalRow = try? await SupabaseService.shared.fetch(
            from: "calendar",
            query: ["network_id": "eq.\(trip.networkId)", "service_id": "eq.\(serviceId)"],
            select: "monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date",
            limit: 1
        ).first else { return true }

        guard let start = parseGtfsDate(cal.startDate),
              let end   = parseGtfsDate(cal.endDate) else { return false }

        let stripped = Calendar.current.startOfDay(for: date)
        guard stripped >= start, stripped <= end else { return false }

        let weekday = Calendar.current.component(.weekday, from: date) // 1=Sun..7=Sat
        switch weekday {
        case 1: return cal.sunday
        case 2: return cal.monday
        case 3: return cal.tuesday
        case 4: return cal.wednesday
        case 5: return cal.thursday
        case 6: return cal.friday
        case 7: return cal.saturday
        default: return false
        }
    }

    /// Une grille indisponible, partielle ou sans l'ancien identifiant ne prouve
    /// pas l'absence de service. Ne jamais bloquer le suivi avec ce faux négatif.
    private static func citywayLineRunsOnDate(
        for trip: FavoriteTrip,
        date: Date
    ) async -> Bool? {
        guard let route = await fetchRoute(for: trip) else { return nil }
        if IDFMTransportSource.matches(trip.networkId) {
            do { return try await idfmPublishedSegment(for: trip, date: date, route: route) != nil }
            catch { return nil }
        }
        let tripId = await resolveStoredTripId(trip, date: date)
        return await publishedCitywaySegment(for: trip, tripId: tripId, date: date, route: route) == nil ? nil : true
    }

    /// Les arrêts IDFM sont des StopPointId bruts, jamais des alias GTFS.
    /// La course peut changer d'identifiant : les deux passages et le sens
    /// doivent toujours correspondre exactement à la sélection enregistrée.
    private static func idfmPublishedSegment(
        for trip: FavoriteTrip, date: Date, route: BusRoute
    ) async throws -> FavoriteTripPublishedCitywaySegment? {
        try await FavoriteTripCreationService.shared.resolvePublishedCitywayTrip(
            route: route, date: date,
            journeyIDs: [trip.citywayVjourneyId, Int(trip.tripId)].compactMap { $0 },
            segment: FavoriteTripCitywaySavedSegment(
                directionId: trip.directionId,
                departureStopIDs: Set([Int(trip.departureStopId)].compactMap { $0 }),
                arrivalStopIDs: Set([Int(trip.arrivalStopId)].compactMap { $0 }),
                departureName: trip.departureStopName, arrivalName: trip.arrivalStopName,
                departureTime: trip.scheduledDepartureTime, arrivalTime: trip.scheduledArrivalTime
            )
        )
    }

    private static func publishedCitywaySegment(
        for trip: FavoriteTrip,
        tripId: String,
        date: Date,
        route: BusRoute,
        departureTime: String? = nil,
        arrivalTime: String? = nil
    ) async -> FavoriteTripPublishedCitywaySegment? {
        let mapped = await CitywayScheduleMapStore.vJourneyId(networkId: trip.networkId, tripId: tripId, date: date)
        let candidates = [mapped, trip.citywayVjourneyId, Int(trip.tripId)].compactMap { $0 }
        guard !candidates.isEmpty else { return nil }
        await CitywayScheduleMapStore.preloadStopMap(networkId: trip.networkId)
        return try? await FavoriteTripCreationService.shared.resolvePublishedCitywayTrip(
            route: route, date: date, journeyIDs: candidates,
            segment: FavoriteTripCitywaySavedSegment(
                directionId: trip.directionId,
                departureStopIDs: Set(CitywayScheduleMapStore.cachedCitywayStopIds(networkId: trip.networkId, stopId: trip.departureStopId)),
                arrivalStopIDs: Set(CitywayScheduleMapStore.cachedCitywayStopIds(networkId: trip.networkId, stopId: trip.arrivalStopId)),
                departureName: trip.departureStopName, arrivalName: trip.arrivalStopName,
                departureTime: trip.scheduledDepartureTime ?? departureTime,
                arrivalTime: trip.scheduledArrivalTime ?? arrivalTime
            )
        )
    }

    private static func gtfsDateString(_ date: Date) -> String {
        let c = Calendar.current
        return String(format: "%04d%02d%02d",
                      c.component(.year,  from: date),
                      c.component(.month, from: date),
                      c.component(.day,   from: date))
    }

    private static func parseGtfsDate(_ str: String) -> Date? {
        let s = str.replacingOccurrences(of: "-", with: "")
        guard s.count == 8,
              let y = Int(s.prefix(4)),
              let m = Int(s.dropFirst(4).prefix(2)),
              let d = Int(s.suffix(2)) else { return nil }
        return Calendar.current.date(from: DateComponents(year: y, month: m, day: d))
    }

    func removeTrip(_ trip: FavoriteTrip) async -> Bool {
        guard let userId = AuthStore.shared.currentUser?.id,
              !removingTripIDs.contains(trip.id) else { return false }
        removingTripIDs.insert(trip.id)
        defer { removingTripIDs.remove(trip.id) }
        do {
            try await SupabaseService.shared.removeFavoriteTrip(
                userId: userId, networkId: trip.networkId, tripId: trip.tripId,
                departureStopId: trip.departureStopId, arrivalStopId: trip.arrivalStopId
            )
            guard AuthStore.shared.currentUser?.id == userId else { return false }
            favoriteTrips.removeAll { $0.id == trip.id }
            tripDetails[trip.id] = nil
            citywayPayloads[trip.id] = nil
            calendarCache = [:]
            errorMessage = nil
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
            return true
        } catch {
            guard AuthStore.shared.currentUser?.id == userId else { return false }
            errorMessage = "Le trajet n’a pas pu être retiré. Il reste dans vos favoris."
            return false
        }
    }

    private func loadDetails(for trips: [FavoriteTrip], date: Date) async -> [String: FavoriteTripDetail] {
        await withTaskGroup(of: Void.self) { group in
            for network in Set(trips.map(\.networkId)) {
                group.addTask {
                    guard (try? await GTFSAppSource.resolve(networkId: network)) == false else { return }
                    await CitywayScheduleMapStore.preloadStopMap(networkId: network)
                }
            }
        }
        let byRoute = Dictionary(grouping: trips, by: { "\($0.networkId)|\($0.routeId ?? "")" })
        let routes = await withTaskGroup(of: (String, BusRoute?).self) { group in
            for (key, values) in byRoute {
                guard let trip = values.first else { continue }
                group.addTask { (key, await Self.fetchRoute(for: trip)) }
            }
            var result: [String: BusRoute] = [:]
            for await (key, route) in group { result[key] = route }
            return result
        }
        return await withTaskGroup(of: (String, FavoriteTripDetail?).self) { group in
            for trip in trips {
                group.addTask { [trip] in
                    let detail = await Self.fetchDetail(for: trip, date: date, route: routes["\(trip.networkId)|\(trip.routeId ?? "")"])
                    return (trip.id, detail)
                }
            }
            var out: [String: FavoriteTripDetail] = [:]
            for await (id, detail) in group {
                if let detail {
                    out[id] = detail
                }
            }
            return out
        }
    }

    private static func fetchDetail(for trip: FavoriteTrip, date: Date, route: BusRoute?) async -> FavoriteTripDetail? {
        do {
            if try await GTFSAppSource.resolve(networkId: trip.networkId) {
                return await fetchPublishedGTFSDetail(for: trip, date: date, route: route)
            }
        } catch {
            return savedGTFSDetail(for: trip, route: route,
                notice: "Actualisation indisponible. Vos horaires enregistrés restent affichés.")
        }
        if IDFMTransportSource.matches(trip.networkId) {
            if let native = IDFMGTFSNativeSchedule.parseFavoriteID(trip.tripId) {
                let sameDay = native.serviceDay == IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: date)
                var detail = FavoriteTripDetail(departureTime: trip.scheduledDepartureTime,
                    arrivalTime: trip.scheduledArrivalTime,
                    departureStopSequence: IDFMGTFSNativeSchedule.parseFavoriteStopID(trip.departureStopId)?.order,
                    arrivalStopSequence: IDFMGTFSNativeSchedule.parseFavoriteStopID(trip.arrivalStopId)?.order,
                    route: route, resolvedTripId: trip.tripId, resolvedDepartureStopId: trip.departureStopId,
                    resolvedArrivalStopId: trip.arrivalStopId,
                    scheduleNotice: sameDay ? "Prévisions temps réel indisponibles pour ce trajet."
                        : "Trajet enregistré pour le \(native.serviceDay).",
                    departureStopName: trip.departureStopName, arrivalStopName: trip.arrivalStopName,
                    headsign: trip.tripHeadsign)
                if sameDay, let routeId = trip.routeId,
                   let batch = try? await FavoriteTripIDFMRealtimeService.nativePredictions(routeId: routeId) {
                    applyIDFMNativePredictions(batch, to: &detail, trip: trip, date: date)
                }
                return detail
            }
            var segment: FavoriteTripPublishedCitywaySegment?
            var notice: String?
            if let route {
                do {
                    segment = try await idfmPublishedSegment(for: trip, date: date, route: route)
                    if segment == nil { notice = "Ce trajet n’est pas publié pour ce jour. Horaires enregistrés affichés." }
                } catch {
                    notice = "Actualisation indisponible. Vos horaires enregistrés restent affichés."
                }
            } else {
                notice = "Ligne indisponible. Vos horaires enregistrés restent affichés."
            }
            var departureName = segment?.boarding.stops?.stopName
            var arrivalName = segment?.arrival.stops?.stopName
            var headsign = segment?.trip.departure.headsign
            if segment == nil {
                // A day without this journey still has useful stop/line
                // metadata. It never changes the saved segment or its times.
                async let stopMetadata = IDFMTransportService.shared.stopMetadata(
                    ids: [trip.departureStopId, trip.arrivalStopId]
                )
                async let directionNames = try? IDFMTransportService.shared.directionNames(routeId: trip.routeId ?? "")
                let (stops, names) = await (stopMetadata, directionNames)
                departureName = stops[trip.departureStopId]?.stopName
                arrivalName = stops[trip.arrivalStopId]?.stopName
                if let direction = trip.directionId { headsign = names?[direction + 1] }
            }
            return FavoriteTripDetail(
                departureTime: segment?.boarding.departureTime ?? segment?.boarding.arrivalTime ?? trip.scheduledDepartureTime,
                arrivalTime: segment?.arrival.arrivalTime ?? segment?.arrival.departureTime ?? trip.scheduledArrivalTime,
                departureStopSequence: segment?.boarding.stopSequence,
                arrivalStopSequence: segment?.arrival.stopSequence, route: route,
                resolvedTripId: trip.tripId,
                resolvedDepartureStopId: trip.departureStopId,
                resolvedArrivalStopId: trip.arrivalStopId,
                citywayJourneyId: segment?.trip.departure.citywayVjourneyId,
                stopTimes: segment?.trip.stopTimes ?? [],
                citywayStopTimes: segment?.trip.stopTimes ?? [],
                scheduleNotice: notice,
                departureStopName: departureName,
                arrivalStopName: arrivalName,
                headsign: headsign
            )
        }
        let tripId = await resolveStoredTripId(trip, date: date)
        var depStopId = await resolvedGtfsStopId(networkId: trip.networkId, stored: trip.departureStopId)
        var arrStopId = await resolvedGtfsStopId(networkId: trip.networkId, stored: trip.arrivalStopId)
        var rows = await loadTripStopTimes(
            networkId: trip.networkId,
            tripId: tripId,
            routeId: trip.routeId
        )
        // Un stop_id GTFS numérique reste un identifiant GTFS lorsqu'il figure
        // dans la course. Ne pas le confondre avec un StopPoint Cityway homonyme.
        if rows.contains(where: { $0.stopId == trip.departureStopId }) { depStopId = trip.departureStopId }
        if rows.contains(where: { $0.stopId == trip.arrivalStopId }) { arrStopId = trip.arrivalStopId }

        var publishedSegment: FavoriteTripPublishedCitywaySegment?
        if let route {
            publishedSegment = await publishedCitywaySegment(
                for: trip, tripId: tripId, date: date, route: route,
                departureTime: matchStopTime(in: rows, stopId: depStopId, stopName: trip.departureStopName,
                    clock: trip.scheduledDepartureTime, field: .departure).time,
                arrivalTime: matchStopTime(in: rows, stopId: arrStopId, stopName: trip.arrivalStopName,
                    clock: trip.scheduledArrivalTime, field: .arrival).time
            )
        }
        let published = publishedSegment?.trip
        // Les heures sauvées ne remplacent pas la liste des passages. Sans GTFS,
        // la grille exacte de cette course permet de suivre les arrêts Cityway.
        if rows.isEmpty, let published {
            rows = published.stopTimes.map { row in
                let id = row.stopId.flatMap(Int.init).flatMap {
                    CitywayScheduleMapStore.cachedStopId(networkId: trip.networkId, citywayStopId: $0)
                } ?? row.stopId
                return StopTimeEntry(stopId: id, arrivalTime: row.arrivalTime, departureTime: row.departureTime,
                    stopSequence: row.stopSequence,
                    stops: StopInfo(stopId: id, stopName: row.stops?.stopName, city: row.stops?.city,
                        stopDesc: row.stops?.stopDesc, stopLat: row.stops?.stopLat, stopLon: row.stops?.stopLon))
            }
        }

        var departure = matchStopTime(
            in: rows,
            stopId: depStopId,
            stopName: trip.departureStopName,
            clock: trip.scheduledDepartureTime,
            field: .departure
        )
        var arrival = matchStopTime(
            in: rows,
            stopId: arrStopId,
            stopName: trip.arrivalStopName,
            clock: trip.scheduledArrivalTime,
            field: .arrival
        )

        // Ces heures sont celles choisies dans la grille lors de la mise en
        // favori. Elles rendent la carte robuste si le GTFS ou le mapping
        // Cityway journalier n'est pas encore disponible.
        if departure.time == nil, let saved = trip.scheduledDepartureTime {
            departure = StopTimeInfo(time: saved, stopSequence: departure.stopSequence)
        }
        if arrival.time == nil, let saved = trip.scheduledArrivalTime {
            arrival = StopTimeInfo(time: saved, stopSequence: arrival.stopSequence)
        }

        if departure.time == nil || arrival.time == nil,
           let cityway = await fetchCitywayTimes(
               for: trip,
               date: date,
               departureClock: departure.time
           ) {
            if departure.time == nil {
                departure = StopTimeInfo(time: cityway.departure, stopSequence: departure.stopSequence)
            }
            if arrival.time == nil {
                arrival = StopTimeInfo(time: cityway.arrival, stopSequence: arrival.stopSequence)
            }
        }

        return FavoriteTripDetail(
            departureTime: departure.time,
            arrivalTime: arrival.time,
            departureStopSequence: departure.stopSequence,
            arrivalStopSequence: arrival.stopSequence,
            route: route,
            resolvedTripId: tripId,
            resolvedDepartureStopId: depStopId,
            resolvedArrivalStopId: arrStopId,
            // Même un mapping daté peut être obsolète : seule la course dont
            // les deux passages ont été vérifiés dans la grille peut être suivie.
            citywayJourneyId: published?.departure.citywayVjourneyId,
            stopTimes: rows,
            citywayStopTimes: published?.stopTimes ?? [],
            citywayDepartureStopSequence: publishedSegment?.boarding.stopSequence
        )
    }

    private static func savedGTFSDetail(for trip: FavoriteTrip, route: BusRoute?, notice: String) -> FavoriteTripDetail {
        FavoriteTripDetail(departureTime: trip.scheduledDepartureTime, arrivalTime: trip.scheduledArrivalTime,
            departureStopSequence: nil, arrivalStopSequence: nil, route: route,
            resolvedTripId: trip.tripId, resolvedDepartureStopId: trip.departureStopId,
            resolvedArrivalStopId: trip.arrivalStopId, scheduleNotice: notice,
            departureStopName: trip.departureStopName, arrivalStopName: trip.arrivalStopName,
            headsign: trip.tripHeadsign, gtfsScheduleConfirmed: false)
    }

    private static func fetchPublishedGTFSDetail(for trip: FavoriteTrip, date: Date, route: BusRoute?) async -> FavoriteTripDetail {
        do {
            let tripId: String, departureId: String, arrivalId: String
            var storedDeparture: IDFMPublishedGTFSIdentity.Stop?, storedArrival: IDFMPublishedGTFSIdentity.Stop?
            if IDFMTransportSource.matches(trip.networkId) {
                guard let identity = IDFMPublishedGTFSIdentity.trip(trip.tripId),
                      let departure = IDFMPublishedGTFSIdentity.stop(trip.departureStopId),
                      let arrival = IDFMPublishedGTFSIdentity.stop(trip.arrivalStopId) else {
                    return savedGTFSDetail(for: trip, route: route,
                        notice: "Ce favori utilise un ancien identifiant. Vos horaires sont conservés ; choisissez un départ dans les nouveaux horaires pour actualiser son suivi.")
                }
                if let day = identity.serviceDay, day != GTFSAppSource.serviceDateString(on: date) {
                    return savedGTFSDetail(for: trip, route: route, notice: "Trajet enregistré pour le \(day).")
                }
                tripId = identity.tripId; departureId = departure.stopId; arrivalId = arrival.stopId
                storedDeparture = departure; storedArrival = arrival
            } else {
                tripId = trip.tripId; departureId = trip.departureStopId; arrivalId = trip.arrivalStopId
            }
            let source = GTFSAppDataService.shared
            let manifest = try await source.manifest(networkId: trip.networkId)
            guard let published = try await source.lookupTrip(networkId: trip.networkId, tripId: tripId),
                  trip.routeId == nil || published.routeId == trip.routeId else {
                return savedGTFSDetail(for: trip, route: route,
                    notice: "Ce trajet n’existe plus sous cet identifiant. Choisissez un nouveau départ pour actualiser le favori.")
            }
            guard try await source.tripRunsOnDate(networkId: trip.networkId, tripId: tripId, date: date) else {
                return savedGTFSDetail(for: trip, route: route,
                    notice: "Ce trajet ne circule pas à cette date. Vos horaires enregistrés restent affichés.")
            }
            let rows = try await source.tripStopTimes(networkId: trip.networkId, tripId: tripId)
            let segment: (boarding: StopTimeEntry, arrival: StopTimeEntry)?
            if let departure = storedDeparture, let arrival = storedArrival,
               departure.sequence != nil || arrival.sequence != nil {
                if let boarding = IDFMPublishedGTFSIdentity.visit(in: rows, stop: departure),
                   let alighting = IDFMPublishedGTFSIdentity.visit(in: rows, stop: arrival),
                   let start = boarding.stopSequence, let end = alighting.stopSequence, start < end,
                   let startTime = (boarding.departureTime ?? boarding.arrivalTime).flatMap(GTFSAppSource.secondsFromGTFS),
                   let endTime = (alighting.arrivalTime ?? alighting.departureTime).flatMap(GTFSAppSource.secondsFromGTFS), startTime <= endTime {
                    segment = (boarding, alighting)
                } else { segment = nil }
            } else {
                segment = PublishedGTFSFavoriteStopResolver.segment(in: rows,
                    departureId: departureId, arrivalId: arrivalId,
                    departureClock: trip.scheduledDepartureTime, arrivalClock: trip.scheduledArrivalTime)
            }
            guard let segment else {
                return savedGTFSDetail(for: trip, route: route,
                    notice: "Les arrêts de ce trajet ont changé. Choisissez à nouveau votre départ et votre arrivée.")
            }
            guard try await source.manifest(networkId: trip.networkId).version == manifest.version else {
                throw GTFSAppDataError.unavailableVersion
            }
            return FavoriteTripDetail(departureTime: segment.boarding.departureTime ?? segment.boarding.arrivalTime,
                arrivalTime: segment.arrival.arrivalTime ?? segment.arrival.departureTime,
                departureStopSequence: segment.boarding.stopSequence, arrivalStopSequence: segment.arrival.stopSequence,
                route: route, resolvedTripId: tripId, resolvedDepartureStopId: departureId,
                resolvedArrivalStopId: arrivalId, stopTimes: rows,
                departureStopName: segment.boarding.stops?.stopName ?? trip.departureStopName,
                arrivalStopName: segment.arrival.stops?.stopName ?? trip.arrivalStopName,
                headsign: published.displayHeadsign ?? trip.tripHeadsign, gtfsScheduleConfirmed: true, gtfsTimeZone: manifest.timezone)
        } catch {
            return savedGTFSDetail(for: trip, route: route,
                notice: "Actualisation indisponible. Vos horaires enregistrés restent affichés.")
        }
    }

    private static func citywayDepartureSequence(in rows: [StopTimeEntry], trip: FavoriteTrip) -> Int? {
        let mapped = CitywayScheduleMapStore.cachedCitywayStopIds(networkId: trip.networkId, stopId: trip.departureStopId)
        let ids = Set(mapped.isEmpty ? [Int(trip.departureStopId)].compactMap { $0 } : mapped)
        let name = CitywaySDHTimelineAnchor.normalizeStopName(trip.departureStopName)
        func matchesSavedCall(_ row: StopTimeEntry) -> Bool {
            guard !name.isEmpty, CitywaySDHTimelineAnchor.normalizeStopName(row.displayName) == name else { return false }
            guard let clock = trip.scheduledDepartureTime else { return true }
            guard let time = row.departureTime ?? row.arrivalTime else { return false }
            return SupabaseService.clocksMatch(time, clock)
        }
        var candidates = rows.filter { $0.stopId.flatMap(Int.init).map(ids.contains) == true }
        // Sans mapping, un numéro GTFS peut coïncider avec un autre StopPoint.
        // Le numéro seul ne prouve pas le rang de l'arrêt dans la grille SAE.
        if mapped.isEmpty { candidates = candidates.filter(matchesSavedCall) }
        if candidates.isEmpty {
            candidates = rows.filter(matchesSavedCall)
        }
        if candidates.count == 1 { return candidates.first?.stopSequence }
        guard let clock = trip.scheduledDepartureTime else { return nil }
        let timed = candidates.filter { row in
            guard let value = row.departureTime ?? row.arrivalTime else { return false }
            return SupabaseService.clocksMatch(value, clock)
        }
        return timed.count == 1 ? timed.first?.stopSequence : nil
    }

    private enum StopTimeField {
        case departure
        case arrival
    }

    private struct StopTimeInfo {
        let time: String?
        let stopSequence: Int?
    }

    private static func resolveStoredTripId(_ trip: FavoriteTrip, date: Date) async -> String {
        let stored = trip.tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stored.isEmpty, Int(stored) != nil else { return stored }
        if await tripIdExists(networkId: trip.networkId, tripId: stored, routeId: trip.routeId) {
            return stored
        }
        if let vj = Int(stored) {
            let dates = [date]
            var seen = Set<String>()
            for candidate in dates {
                let key = DateFormatter.shortDate.string(from: candidate)
                guard seen.insert(key).inserted else { continue }
                if let mapped = await CitywayScheduleMapStore.tripId(
                    networkId: trip.networkId,
                    vJourneyId: vj,
                    date: candidate
                ), !mapped.isEmpty {
                    return mapped
                }
            }
        }
        return stored
    }

    private static func tripIdExists(networkId: String, tripId: String, routeId: String?) async -> Bool {
        if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            if let rows = try? await BusScheduleService.shared.loadTripStopTimes(
                networkId: networkId,
                tripId: tripId,
                screen: "MyTrips.exists",
                recordDiagnostics: false
            ), !rows.isEmpty {
                return true
            }
        }
        struct TripRow: Decodable { let tripId: String }
        let rows: [TripRow] = (try? await SupabaseService.shared.fetch(
            from: "trips",
            query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)"],
            select: "trip_id",
            limit: 1
        )) ?? []
        return rows.first != nil
    }

    private static func resolvedGtfsStopId(networkId: String, stored: String) async -> String {
        await CitywayScheduleMapStore.preloadStopMap(networkId: networkId)
        if let citywayId = Int(stored),
           let mapped = CitywayScheduleMapStore.cachedStopId(networkId: networkId, citywayStopId: citywayId),
           !mapped.isEmpty {
            return mapped
        }
        return stored
    }

    private static func loadTripStopTimes(
        networkId: String,
        tripId: String,
        routeId: String?
    ) async -> [StopTimeEntry] {
        if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
            if let rows = try? await BusScheduleService.shared.loadTripStopTimes(
                networkId: networkId,
                tripId: tripId,
                screen: "MyTrips"
            ), !rows.isEmpty {
                return rows
            }
            return []
        }
        let exact: [StopTimeEntry] = (try? await SupabaseService.shared.fetch(
            from: "stop_times",
            query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)"],
            select: "stop_id,arrival_time,departure_time,stop_sequence,stops(stop_id,stop_name,city,stop_desc,stop_lat,stop_lon)",
            order: "stop_sequence"
        )) ?? []
        if !exact.isEmpty { return exact }
        // Identité introuvable : garder les heures enregistrées, sans emprunter
        // la grille d’une autre course via le repli historique par suffixe.
        return []
    }

    private static func matchStopTime(in rows: [StopTimeEntry], stopId: String, stopName: String, clock: String?, field: StopTimeField) -> StopTimeInfo {
        var candidates = rows.filter { stopIdsMatch($0.stopId, stopId) || stopIdsMatch($0.stops?.stopId, stopId) }
        if candidates.isEmpty {
            let needle = CitywaySDHTimelineAnchor.normalizeStopName(stopName)
            if !needle.isEmpty { candidates = rows.filter { CitywaySDHTimelineAnchor.normalizeStopName($0.displayName) == needle } }
        }
        if candidates.count == 1, let row = candidates.first { return stopTimeInfo(row, field: field) }
        if let clock {
            let matching = candidates.filter { row in
                guard let time = stopTimeInfo(row, field: field).time else { return false }
                return SupabaseService.clocksMatch(time, clock)
            }
            if matching.count == 1, let row = matching.first { return stopTimeInfo(row, field: field) }
        }
        return StopTimeInfo(time: nil, stopSequence: nil)
    }

    private static func stopTimeInfo(_ row: StopTimeEntry, field: StopTimeField) -> StopTimeInfo {
        let time = field == .departure
            ? (row.departureTime ?? row.arrivalTime)
            : (row.arrivalTime ?? row.departureTime)
        return StopTimeInfo(time: time, stopSequence: row.stopSequence)
    }

    private static func stopIdsMatch(_ lhs: String?, _ rhs: String) -> Bool {
        FavoriteTripRealtimeIdentity.matches(lhs, rhs)
    }

    private static func fetchCitywayTimes(
        for trip: FavoriteTrip,
        date: Date,
        departureClock: String?
    ) async -> (departure: String?, arrival: String?)? {
        let routeId = trip.routeId ?? ""
        let shortName = trip.routeShortName ?? routeId
        guard !routeId.isEmpty || !shortName.isEmpty else { return nil }
        guard let bundle = try? await CitywayLineScheduleService.shared.load(
            networkId: trip.networkId,
            routeShortName: shortName,
            routeId: routeId.isEmpty ? shortName : routeId,
            date: date
        ) else { return nil }

        await CitywayScheduleMapStore.preloadStopMap(networkId: trip.networkId)
        // Depuis le correctif d'enregistrement, le favori contient un `trip_id`
        // GTFS. Il faut donc faire l'inverse du mapping avant d'interroger la
        // grille Cityway ; `Int(trip.tripId)` ne marche que pour les anciens
        // favoris qui stockaient directement le VJourneyId.
        let mappedVj = await CitywayScheduleMapStore.vJourneyId(
            networkId: trip.networkId,
            tripId: trip.tripId,
            date: date
        )

        func times(
            in schedule: CitywayLineSchedule,
            tripId: Int
        ) -> (departure: String?, arrival: String?)? {
            let depStop = citywayStop(
                in: schedule,
                tripId: tripId,
                networkId: trip.networkId,
                matching: trip.departureStopId,
                name: trip.departureStopName
            )
            let arrStop = citywayStop(
                in: schedule,
                tripId: tripId,
                networkId: trip.networkId,
                matching: trip.arrivalStopId,
                name: trip.arrivalStopName
            )
            let dep = depStop.flatMap { schedule.cell(stop: $0, tripId: tripId)?.displayTime }
            let arr = arrStop.flatMap { schedule.cell(stop: $0, tripId: tripId)?.displayTime }
            guard dep != nil || arr != nil else { return nil }
            return (dep, arr)
        }

        // Cas nominal : l'ID est conservé dans le favori ou dans la table de
        // correspondance journalière.
        if let vj = trip.citywayVjourneyId ?? mappedVj ?? Int(trip.tripId) {
            for schedule in bundle.schedules.values {
                guard schedule.trips.contains(where: { $0.id == vj }) else { continue }
                if let result = times(in: schedule, tripId: vj) { return result }
            }
        }

        // Anciens favoris : le mapping journalier peut être vide. On retrouve
        // alors la course Cityway par le départ déjà lu dans le GTFS et par son
        // terminus. L'heure rend la recherche déterministe entre plusieurs
        // courses de la même ligne.
        guard let departureClock else { return nil }
        let wantedHeadsign = CitywaySDHTimelineAnchor.normalizeStopName(trip.tripHeadsign ?? "")
        var matches: [(schedule: CitywayLineSchedule, tripId: Int, score: Int)] = []
        for schedule in bundle.schedules.values {
            for candidate in schedule.trips {
                guard let depStop = citywayStop(
                    in: schedule,
                    tripId: candidate.id,
                    networkId: trip.networkId,
                    matching: trip.departureStopId,
                    name: trip.departureStopName
                ) else { continue }
                guard let cell = schedule.cell(stop: depStop, tripId: candidate.id),
                      SupabaseService.clocksMatch(cell.displayTime, departureClock)
                else { continue }
                let candidateHeadsign = CitywaySDHTimelineAnchor.normalizeStopName(candidate.destination)
                let headsignMatches = wantedHeadsign.isEmpty
                    || candidateHeadsign == wantedHeadsign
                    || candidateHeadsign.contains(wantedHeadsign)
                    || wantedHeadsign.contains(candidateHeadsign)
                if headsignMatches {
                    var score = candidateHeadsign == wantedHeadsign ? 4 : 1
                    if trip.directionId == schedule.direction { score += 2 }
                    if citywayStop(
                        in: schedule,
                        tripId: candidate.id,
                        networkId: trip.networkId,
                        matching: trip.arrivalStopId,
                        name: trip.arrivalStopName
                    ) != nil {
                        score += 5
                    }
                    matches.append((schedule, candidate.id, score))
                }
            }
        }
        if let bestScore = matches.map(\.score).max() {
            let best = matches.filter { $0.score == bestScore }
            guard best.count == 1, let only = best.first else { return nil }
            return times(in: only.schedule, tripId: only.tripId)
        }
        return nil
    }

    private static func citywayStop(
        in schedule: CitywayLineSchedule,
        tripId: Int,
        networkId: String,
        matching stopId: String,
        name: String
    ) -> CitywayScheduleStop? {
        let mappedCitywayIds = CitywayScheduleMapStore.cachedCitywayStopIds(
            networkId: networkId,
            stopId: stopId
        )
        for mappedCitywayId in mappedCitywayIds {
            if let stop = schedule.stops.first(where: {
                ($0.id == mappedCitywayId || $0.logicalId == mappedCitywayId)
                    && schedule.cell(stop: $0, tripId: tripId) != nil
            }) {
                return stop
            }
        }
        if let id = Int(stopId),
           let stop = schedule.stops.first(where: { $0.id == id || $0.logicalId == id }),
           schedule.cell(stop: stop, tripId: tripId) != nil {
            return stop
        }
        if let stop = schedule.stops.first(where: {
            ($0.code == stopId || String($0.id) == stopId)
                && schedule.cell(stop: $0, tripId: tripId) != nil
        }) {
            return stop
        }
        let needle = CitywaySDHTimelineAnchor.normalizeStopName(name)
        guard !needle.isEmpty else { return nil }
        return schedule.stops.first {
            let candidate = CitywaySDHTimelineAnchor.normalizeStopName($0.name)
            let namesMatch = candidate == needle
                || (needle.count >= 8 && candidate.contains(needle))
                || (candidate.count >= 8 && needle.contains(candidate))
            return namesMatch && schedule.cell(stop: $0, tripId: tripId) != nil
        }
    }

    private static func fetchRoute(for trip: FavoriteTrip) async -> BusRoute? {
        guard let routeId = trip.routeId else { return nil }
        do {
            if try await GTFSAppSource.resolve(networkId: trip.networkId) {
                return try await GTFSAppDataService.shared.routes(networkId: trip.networkId).first { $0.routeId == routeId }
            }
        } catch { return nil }
        if IDFMTransportSource.matches(trip.networkId) {
            return try? await IDFMTransportService.shared.route(id: routeId)
        }
        if await BusScheduleService.shared.supportsStorage(networkId: trip.networkId) {
            return await BusScheduleService.shared.loadRoute(
                networkId: trip.networkId,
                routeId: routeId
            )
        }
        do {
            let rows: [BusRoute] = try await SupabaseService.shared.fetch(
                from: "routes",
                query: [
                    "network_id": "eq.\(trip.networkId)",
                    "route_id": "eq.\(routeId)"
                ],
                limit: 1
            )
            return rows.first
        } catch {
            return nil
        }
    }
}

/// Calculs déterministes du suivi : aucune interpolation géographique présentée comme une mesure.
enum FavoriteTripTrackingPolicy {
    static func clockMinutes(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let values = raw.split(separator: ":")
        guard values.count >= 2, let hour = Int(values[0]), let minute = Int(values[1]),
              (0...71).contains(hour), (0...59).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    static func scheduledDate(_ clock: String?, serviceDate: Date, gtfsTimeZone: String? = nil) -> Date? {
        if let gtfsTimeZone {
            guard let clock else { return nil }
            return GTFSAppSource.dateFromGTFS(clock, on: serviceDate, timeZone: gtfsTimeZone)
        }
        guard let minutes = clockMinutes(clock) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let base = calendar.startOfDay(for: serviceDate)
        guard let day = calendar.date(byAdding: .day, value: minutes / (24 * 60), to: base) else { return nil }
        return calendar.date(bySettingHour: (minutes / 60) % 24, minute: minutes % 60, second: 0, of: day)
    }

    static func arrivalDate(departure: String?, arrival: String?, serviceDate: Date, gtfsTimeZone: String? = nil) -> Date? {
        guard var end = scheduledDate(arrival, serviceDate: serviceDate, gtfsTimeZone: gtfsTimeZone) else { return nil }
        if let start = scheduledDate(departure, serviceDate: serviceDate, gtfsTimeZone: gtfsTimeZone), end < start {
            // A published feed must express the next day with >24h; never invent an operating day.
            guard gtfsTimeZone == nil else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
            end = calendar.date(byAdding: .day, value: 1, to: end) ?? end
        }
        return end
    }

    static func isNearTrip(departure: String?, arrival: String?, serviceDate: Date, now: Date = Date(), gtfsTimeZone: String? = nil) -> Bool {
        guard let start = scheduledDate(departure, serviceDate: serviceDate, gtfsTimeZone: gtfsTimeZone) else { return false }
        var end = arrivalDate(departure: departure, arrival: arrival, serviceDate: serviceDate, gtfsTimeZone: gtfsTimeZone) ?? start.addingTimeInterval(60 * 60)
        // Fenêtre plafonnée : une erreur d'horaire ne déclenche pas une journée de polling.
        end = min(end, start.addingTimeInterval(4 * 60 * 60))
        return now >= start.addingTimeInterval(-60 * 60) && now <= end.addingTimeInterval(30 * 60)
    }

    static func isFresh(_ observedAt: Date?, now: Date = Date(), maxAge: TimeInterval = 120) -> Bool {
        guard let observedAt else { return false }
        let age = now.timeIntervalSince(observedAt)
        return age >= -5 && age < maxAge
    }

    static func progress(sequences: [Int], currentSequence: Int?, departureSequence: Int?, status: String?) -> (remaining: Int, passed: Bool)? {
        guard ["STOPPED_AT", "IN_TRANSIT_TO", "INCOMING_AT"].contains(status ?? ""),
              let currentSequence, let departureSequence else { return nil }
        let ordered = Array(Set(sequences)).sorted()
        guard ordered.count == sequences.count,
              let current = ordered.firstIndex(of: currentSequence),
              let departure = ordered.firstIndex(of: departureSequence) else { return nil }
        let passed = current > departure
        let remaining = max(0, departure - current) + (!passed && status != "STOPPED_AT" ? 1 : 0)
        return (remaining, passed)
    }
}

private struct FavoriteTripTrackingInfo {
    let source: String
    let observedAt: Date?
    var maxAge: TimeInterval = 120
    var expectedDeparture: Date? = nil
    var stopsBeforeDeparture: Int? = nil
    var passedDeparture = false
}

/// Prévision explicite de l'opérateur. Sa fraîcheur est indépendante d'un
/// message GPS ultérieur, qui ne doit pas rajeunir une ancienne prévision.
struct FavoriteTripPrediction {
    let expectedDate: Date
    let updatedAt: Date
    var validUntil: Date? = nil

    func value(at now: Date = Date()) -> Date? {
        guard validUntil.map({ now < $0 }) ?? true else { return nil }
        return FavoriteTripTrackingPolicy.isFresh(updatedAt, now: now) ? expectedDate : nil
    }
}

private struct FavoriteTripManualStatus {
    let fetchedAt: Date
    let cancelled: [CancelledTrip]
    let delayed: [DelayedTrip]
    var suppressed: [FavoriteTripSuppressedStop] = []
}

private struct FavoriteTripSuppressedStop: Decodable {
    let tripId: String
    let stopId: String
    let stopSequence: Int?

    func matches(tripId: String, stopId: String, sequence: Int?) -> Bool {
        self.tripId == tripId && self.stopId == stopId && (stopSequence == nil || stopSequence == sequence)
    }
}

private struct FavoriteTripAdminPosition: Decodable {
    let tripId: String
    let citywayTripId: Int?
    let updatedAt: Date
}

private struct FavoriteTripNetworkUpdate {
    let networkId: String
    let snapshots: [String: TripRealtimeSnapshot]
    let vehicles: [ActiveVehiclePosition]
    let adminPositions: [FavoriteTripAdminPosition]
    let manual: FavoriteTripManualStatus?
    let manualFailed: Bool
    var citywayPredictions: [String: FavoriteTripCitywayRealtimeBatch] = [:]
    var idfmPredictions: [String: FavoriteTripIDFMRealtimeBatch] = [:]
}

private struct FavoriteTripDetail {
    let departureTime: String?
    let arrivalTime: String?
    let departureStopSequence: Int?
    let arrivalStopSequence: Int?
    let route: BusRoute?
    var resolvedTripId: String? = nil
    var resolvedDepartureStopId: String? = nil
    var resolvedArrivalStopId: String? = nil
    var citywayJourneyId: Int? = nil
    var stopTimes: [StopTimeEntry] = []
    var citywayStopTimes: [StopTimeEntry] = []
    var citywayDepartureStopSequence: Int? = nil
    var scheduleNotice: String? = nil
    var departureStopName: String? = nil
    var arrivalStopName: String? = nil
    var headsign: String? = nil
    /// nil = legacy source; false = saved values only, never bind live data to an unverified trip.
    var gtfsScheduleConfirmed: Bool? = nil
    /// Published GTFS clocks are elapsed from local noon minus twelve hours, including DST days.
    var gtfsTimeZone: String? = nil
    var departurePrediction: FavoriteTripPrediction? = nil
    var arrivalPrediction: FavoriteTripPrediction? = nil
    var forecastUpdatedAt: Date? = nil
    var forecastValidUntil: Date? = nil
    var tracking: FavoriteTripTrackingInfo? = nil
    var manualStatus: String? = nil
    var departureDelayMinutes: Int? = nil
    var arrivalDelayMinutes: Int? = nil
    var isCancelled: Bool = false

    var effectiveDepartureTime: String? {
        Self.applyDelay(to: departureTime, delay: displayDepartureDelay)
    }

    var effectiveArrivalTime: String? {
        Self.applyDelay(to: arrivalTime, delay: displayArrivalDelay)
    }

    var displayCancelled: Bool {
        isCancelled && (forecastValidUntil.map({ Date() < $0 }) ?? true)
            && (manualStatus != nil || FavoriteTripTrackingPolicy.isFresh(forecastUpdatedAt)
            || FavoriteTripTrackingPolicy.isFresh(tracking?.observedAt, maxAge: tracking?.maxAge ?? 120))
    }

    var displayDepartureDelay: Int? {
        manualStatus != nil || departurePrediction?.value() != nil ? departureDelayMinutes : nil
    }

    var displayArrivalDelay: Int? {
        manualStatus != nil || arrivalPrediction?.value() != nil ? arrivalDelayMinutes : nil
    }

    func withoutRealtime(keepingPredictionsAt now: Date? = nil) -> FavoriteTripDetail {
        var copy = self
        copy.departureDelayMinutes = nil
        copy.arrivalDelayMinutes = nil
        copy.isCancelled = false
        copy.tracking = nil
        copy.manualStatus = nil
        copy.departurePrediction = nil
        copy.arrivalPrediction = nil
        copy.forecastUpdatedAt = nil
        copy.forecastValidUntil = nil
        // Un rafraîchissement GPS seul ou une erreur HTTP ponctuelle ne retire
        // pas une prévision encore valide. Son horodatage reste inchangé.
        if let now, manualStatus == nil, !isCancelled {
            if departurePrediction?.value(at: now) != nil {
                copy.departurePrediction = departurePrediction
                copy.departureDelayMinutes = departureDelayMinutes
            }
            if arrivalPrediction?.value(at: now) != nil {
                copy.arrivalPrediction = arrivalPrediction
                copy.arrivalDelayMinutes = arrivalDelayMinutes
            }
        }
        return copy
    }

    private static func applyDelay(to time: String?, delay: Int?) -> String? {
        guard let time, !time.isEmpty else { return time }
        guard let delay, delay != 0 else { return time }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return time }
        let total = parts[0] * 60 + parts[1] + delay
        let second = parts.count > 2 ? parts[2] : 0
        return String(format: "%02d:%02d:%02d", total / 60, abs(total % 60), second)
    }
}

private extension DateFormatter {
    static let longFrenchDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM yyyy"
        return f
    }()

    static let dayNameFrench: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE"
        return f
    }()
}

private extension Date {
    var relativeLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(self)    { return "Aujourd'hui" }
        if cal.isDateInTomorrow(self) { return "Demain" }
        if cal.isDateInYesterday(self){ return "Hier" }
        let name = DateFormatter.dayNameFrench.string(from: self)
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}
