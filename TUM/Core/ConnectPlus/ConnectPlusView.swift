import SwiftUI

// MARK: - ConnectPlusView

/// Page CONNECT+ : statut, tableau comparatif Basique vs CONNECT+, achat ou gestion.
struct ConnectPlusView: View {
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var store = ConnectPlusStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var manageError: String?
    @State private var showPrivacyPolicy = false
    @State private var showTermsOfUse = false
    @State private var showAuthRequired = false
    @State private var showAuth = false
    @State private var showRegister = false

    private var subscriptionTitle: String {
        store.product?.displayName ?? "CONNECT+"
    }

    private var isMember: Bool {
        store.hasConnectPlusAccess
    }

    private var effectiveExpiresAt: Date? {
        store.expiresAt ?? auth.profile?.connectPlusExpiresAt
    }

    private var expiryDetailText: String? {
        guard let effectiveExpiresAt, effectiveExpiresAt > Date() else { return nil }
        let formatted = effectiveExpiresAt.formatted(.dateTime.day().month(.abbreviated).year())
        if store.hasStoreKitSubscription {
            if store.willAutoRenew {
                return "Renouvellement automatique le \(formatted)"
            }
            return "Se termine le \(formatted) · renouvellement désactivé"
        }
        if store.isManualAccess {
            return "Accès actif jusqu'au \(formatted)"
        }
        return "Valide jusqu'au \(formatted)"
    }

    private var effectivePeriodStart: Date? {
        let raw = store.periodStartAt ?? auth.currentUser.flatMap {
            ConnectPlusPeriodTracker.periodStart(userId: $0.id)
        }
        guard let effectiveExpiresAt else { return raw }
        return ConnectPlusPeriod.resolvedPeriodStart(
            expiresAt: effectiveExpiresAt,
            periodStart: raw
        )
    }

    private var showsSubDayCountdown: Bool {
        guard let effectiveExpiresAt, effectiveExpiresAt > Date() else { return false }
        return effectiveExpiresAt.timeIntervalSince(Date()) < ConnectPlusPeriod.oneDay
    }

    private var subscribePriceLabel: String {
        store.subscriptionPriceLabel
    }

    private var usesStackedComparison: Bool {
        dynamicTypeSize >= .xxxLarge
            || (horizontalSizeClass == .compact && dynamicTypeSize >= .xLarge)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                heroSection
                if isMember { memberStatusSection }
                comparisonSection
                if isMember {
                    memberActionsSection
                } else {
                    subscribeSection
                }
                Spacer(minLength: 16)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: horizontalSizeClass == .regular ? 560 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("CONNECT+")
        .navigationBarTitleDisplayMode(.large)
        .task {
            if let userId = auth.currentUser?.id {
                await auth.loadProfile(userId: userId)
            }
            await store.refreshStatus()
        }
        .onChange(of: store.purchaseState) { state in
            if case .success = state, isMember {
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    dismiss()
                }
            }
        }
        .sheet(isPresented: $showPrivacyPolicy) {
            NavigationStack { PrivacyPolicyView() }
        }
        .sheet(isPresented: $showTermsOfUse) {
            NavigationStack { TermsOfUseView() }
        }
        .navigationDestination(isPresented: $showAuth) { AuthView() }
        .navigationDestination(isPresented: $showRegister) { RegisterView() }
        .authRequiredAlert(
            isPresented: $showAuthRequired,
            title: "Abonnez-vous à CONNECT+",
            message: "Connectez-vous ou créez un compte pour vous abonner à CONNECT+.",
            icon: ConnectPlusIcon.subscription,
            accentColor: .orange,
            onSignIn: { showAuth = true },
            onRegister: { showRegister = true }
        )
    }

    // MARK: - Hero

    private var heroSection: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.22), Color.orange.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 88, height: 88)
                Image(systemName: isMember ? ConnectPlusIcon.member : ConnectPlusIcon.subscription)
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
            }

            Text(isMember ? "Vous êtes membre CONNECT+" : "Passez à CONNECT+")
                .font(.title2.bold())
                .multilineTextAlignment(.center)

            Text("Comparez les avantages et débloquez le support prioritaire, l'alerte bus en approche et le badge exclusif.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    // MARK: - Statut membre

    private var memberStatusSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(store.hasStoreKitSubscription && !store.willAutoRenew ? "Fin de période" : "Actif")
                    .font(.caption2.bold())
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.12), in: Capsule())
                Spacer()
                if showsSubDayCountdown {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        if let label = ConnectPlusPeriod.remainingTimeLabel(
                            expiresAt: effectiveExpiresAt,
                            periodStart: effectivePeriodStart,
                            now: context.date
                        ) {
                            Text(label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                } else if let label = ConnectPlusPeriod.remainingTimeLabel(
                    expiresAt: effectiveExpiresAt,
                    periodStart: effectivePeriodStart
                ) {
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let progress = ConnectPlusPeriod.remainingProgress(
                expiresAt: effectiveExpiresAt,
                periodStart: effectivePeriodStart
            ) {
                FlatPeriodGauge(progress: progress, height: 6)
            }

            if let expiryDetailText {
                Label(expiryDetailText, systemImage: "calendar")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if store.isManualAccess {
                Text("Accès actif sans abonnement Apple détecté (activation manuelle ou achat non synchronisé).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: - Tableau comparatif (flat design)

    private var comparisonAccent: Color { .orange }
    private var comparisonPlusColumnWidth: CGFloat { 78 }
    private var comparisonFreeColumnWidth: CGFloat { 64 }
    private var comparisonHairline: Color { Color(.separator).opacity(0.55) }
    private var comparisonPlusWash: Color { comparisonAccent.opacity(0.10) }

    private var comparisonSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fonctionnalités")
                .font(.headline)

            Group {
                if usesStackedComparison {
                    stackedComparison
                } else {
                    tableComparison
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(comparisonHairline, lineWidth: 1)
            )
        }
    }

    private var tableComparison: some View {
        VStack(spacing: 0) {
            // En-tête flat
            HStack(spacing: 0) {
                Text("Fonctionnalité")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.vertical, 14)

                Text("Gratuit")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(width: comparisonFreeColumnWidth)
                    .padding(.vertical, 14)

                Text("CONNECT+")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: comparisonPlusColumnWidth)
                    .padding(.vertical, 14)
                    .frame(maxHeight: .infinity)
                    .background(comparisonAccent)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(.tertiarySystemGroupedBackground))

            Rectangle()
                .fill(comparisonHairline)
                .frame(height: 1)

            ForEach(Array(ConnectPlusComparisonFeature.all.enumerated()), id: \.element.id) { index, feature in
                HStack(alignment: .center, spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: feature.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(comparisonAccent)
                            .frame(width: 28, height: 28)
                            .background(comparisonPlusWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        Text(feature.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.trailing, 8)

                    comparisonMark(included: feature.basicIncluded, emphasized: false)
                        .frame(width: comparisonFreeColumnWidth)

                    comparisonMark(included: feature.connectPlusIncluded, emphasized: true)
                        .frame(width: comparisonPlusColumnWidth)
                }
                .padding(.vertical, 13)
                .background(
                    ZStack(alignment: .trailing) {
                        index.isMultiple(of: 2)
                            ? Color.clear
                            : Color(.tertiarySystemFill).opacity(0.45)
                        comparisonPlusWash
                            .frame(width: comparisonPlusColumnWidth)
                    }
                )

                if index < ConnectPlusComparisonFeature.all.count - 1 {
                    Rectangle()
                        .fill(comparisonHairline)
                        .frame(height: 1)
                        .padding(.leading, 54)
                }
            }
        }
    }

    private var stackedComparison: some View {
        VStack(spacing: 0) {
            ForEach(Array(ConnectPlusComparisonFeature.all.enumerated()), id: \.element.id) { index, feature in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Image(systemName: feature.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(comparisonAccent)
                            .frame(width: 28, height: 28)
                            .background(comparisonPlusWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        Text(feature.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        tierStatusChip(title: "Gratuit", included: feature.basicIncluded, emphasized: false)
                        tierStatusChip(title: "CONNECT+", included: feature.connectPlusIncluded, emphasized: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(index.isMultiple(of: 2) ? Color.clear : Color(.tertiarySystemFill).opacity(0.45))

                if index < ConnectPlusComparisonFeature.all.count - 1 {
                    Rectangle()
                        .fill(comparisonHairline)
                        .frame(height: 1)
                }
            }
        }
    }

    private func tierStatusChip(title: String, included: Bool, emphasized: Bool) -> some View {
        HStack(spacing: 8) {
            comparisonMark(included: included, emphasized: emphasized)

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(emphasized && included ? comparisonAccent : (included ? .primary : .secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            emphasized
                ? comparisonPlusWash
                : Color(.tertiarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    emphasized ? comparisonAccent.opacity(0.35) : comparisonHairline,
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(included ? "inclus" : "non inclus")")
    }

    private func comparisonMark(included: Bool, emphasized: Bool) -> some View {
        ZStack {
            if included {
                Circle()
                    .fill(emphasized ? comparisonAccent : Color(.systemGray3))
                    .frame(width: 24, height: 24)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .stroke(Color(.systemGray3), lineWidth: 1.5)
                    .frame(width: 24, height: 24)
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(.systemGray2))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(included ? "Inclus" : "Non inclus")
    }

    // MARK: - Abonnement

    private var subscribeSection: some View {
        VStack(spacing: 12) {
            if store.hasUnlinkedStoreKitSubscription {
                Text(
                    store.isLinkedToAnotherAccount
                        ? "Cet abonnement Apple est déjà lié à un autre compte BusConnect. Connectez-vous avec le compte utilisé pour l’achat."
                        : "Abonnement Apple détecté. S’il s’agit du compte d’origine, utilisez Restaurer les achats."
                )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 4)
            }

            ConnectPlusSubscriptionLegalDisclosure(
                subscriptionTitle: subscriptionTitle,
                priceLabel: subscribePriceLabel,
                onPrivacyPolicy: { showPrivacyPolicy = true },
                onTermsOfUse: { showTermsOfUse = true }
            )

            Button {
                subscribeTapped()
            } label: {
                Group {
                    if store.purchaseState == .purchasing {
                        ProgressView().tint(.white)
                    } else {
                        Text("S'abonner à CONNECT+")
                            .font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.orange)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(store.purchaseState == .purchasing)

            Button {
                restoreTapped()
            } label: {
                Text("Restaurer les achats")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .disabled(store.purchaseState == .purchasing)

            purchaseFeedback
        }
    }

    private func subscribeTapped() {
        guard auth.isAuthenticated else {
            showAuthRequired = true
            return
        }
        Task { await store.purchase() }
    }

    private func restoreTapped() {
        guard auth.isAuthenticated else {
            showAuthRequired = true
            return
        }
        Task { await store.restorePurchases() }
    }

    @ViewBuilder
    private var purchaseFeedback: some View {
        switch store.purchaseState {
        case .success:
            Label("Abonnement activé !", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.subheadline.bold())
        case .failed(let msg):
            Text(msg)
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        case .cancelled:
            Text("Achat annulé.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    // MARK: - Gestion membre

    private var memberActionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                Task { await openAppleSubscriptionManagement() }
            } label: {
                HStack {
                    Text(store.hasStoreKitSubscription && !store.willAutoRenew
                         ? "Réactiver le renouvellement"
                         : "Gérer mon abonnement")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            Text("Ouvre les abonnements Apple. Sélectionnez CONNECT+ puis « Annuler l'abonnement » pour couper le renouvellement. L'accès reste actif jusqu'à la date indiquée.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let manageError {
                Text(manageError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func openAppleSubscriptionManagement() async {
        manageError = nil
        let opened = await store.showManageSubscriptions()
        if !opened {
            manageError = "Impossible d'ouvrir la gestion des abonnements. Réessayez ou allez dans Réglages → Apple ID → Abonnements."
        }
    }
}

// MARK: - Features

private struct ConnectPlusComparisonFeature: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let basicIncluded: Bool
    let connectPlusIncluded: Bool

    static let all: [ConnectPlusComparisonFeature] = [
        .init(
            id: "ads",
            title: "Sans publicité",
            symbol: "nosign",
            basicIncluded: false,
            connectPlusIncluded: true
        ),
        .init(
            id: "support",
            title: "Support prioritaire",
            symbol: "headphones",
            basicIncluded: false,
            connectPlusIncluded: true
        ),
        .init(
            id: "bus_approaching",
            title: "Alerte bus en approche",
            symbol: "bell.badge.fill",
            basicIncluded: false,
            connectPlusIncluded: true
        ),
        .init(
            id: "dark_mode",
            title: "Mode sombre",
            symbol: "moon.fill",
            basicIncluded: false,
            connectPlusIncluded: true
        ),
        .init(
            id: "badge",
            title: "Badge profil",
            symbol: "checkmark.seal.fill",
            basicIncluded: false,
            connectPlusIncluded: true
        ),
    ]
}
