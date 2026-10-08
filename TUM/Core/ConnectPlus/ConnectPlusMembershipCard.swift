import SwiftUI

/// Icône commune CONNECT+ (abonnement / premium).
enum ConnectPlusIcon {
    static let subscription = "star.circle.fill"
    static let member = "checkmark.seal.fill"
}

/// Progression de la période CONNECT+ (dates Apple / mois calendaire, jamais 31 ou 32 figés).
enum ConnectPlusPeriod {
    static let oneDay: TimeInterval = 86_400
    /// Un mois Apple fait 28–31 jours selon le calendrier, jamais 32.
    private static let appleMonthDays = 28...31

    /// Début du mois calendaire qui se termine à `expiresAt`.
    static func calendarMonthStart(before expiresAt: Date) -> Date {
        Calendar.current.date(byAdding: .month, value: -1, to: expiresAt)
            ?? expiresAt.addingTimeInterval(-30 * oneDay)
    }

    /// Fraction de période encore restante (1 = plein, 0 = expiré).
    static func remainingProgress(expiresAt: Date?, periodStart: Date?, now: Date = Date()) -> Double? {
        guard let expiresAt, expiresAt > now else { return nil }
        let start = resolvedPeriodStart(expiresAt: expiresAt, periodStart: periodStart, now: now)
        let total = expiresAt.timeIntervalSince(start)
        guard total > 60 else { return nil }
        let remaining = expiresAt.timeIntervalSince(now)
        return min(1, max(0, remaining / total))
    }

    /// Début de période : date Apple si elle décrit un mois réel, sinon 1 mois calendaire avant la fin.
    static func resolvedPeriodStart(expiresAt: Date, periodStart: Date?, now: Date = Date()) -> Date {
        if let periodStart, periodStart < expiresAt, periodStart <= now {
            let spanDays = Calendar.current.dateComponents([.day], from: periodStart, to: expiresAt).day ?? 0
            // Ancien début + nouvelle fin (renouvellement) ou marge +24 h → recaler sur le mois Apple.
            if spanDays > 31 {
                return calendarMonthStart(before: expiresAt)
            }
            return periodStart
        }
        return calendarMonthStart(before: expiresAt)
    }

    static func remainingDays(expiresAt: Date?, now: Date = Date()) -> Int? {
        guard let expiresAt, expiresAt > now else { return nil }
        let days = Calendar.current.dateComponents([.day], from: now, to: expiresAt).day ?? 0
        return max(0, days)
    }

    static func acquiredDays(expiresAt: Date?, periodStart: Date?) -> Int? {
        guard let expiresAt else { return nil }
        let start = resolvedPeriodStart(expiresAt: expiresAt, periodStart: periodStart)
        let days = Calendar.current.dateComponents([.day], from: start, to: expiresAt).day ?? 0
        return max(1, days)
    }

    /// Libellé du temps restant (jours, ou heures/min si moins de 24 h).
    static func remainingTimeLabel(expiresAt: Date?, periodStart: Date? = nil, now: Date = Date()) -> String? {
        guard let expiresAt, expiresAt > now else { return nil }
        let remaining = expiresAt.timeIntervalSince(now)
        if remaining < oneDay {
            return shortRemainingLabel(remaining: remaining, expiresAt: expiresAt, periodStart: periodStart, now: now)
        }
        return remainingDaysLabel(expiresAt: expiresAt, periodStart: periodStart, now: now)
    }

    static func remainingDaysLabel(expiresAt: Date?, periodStart: Date? = nil, now: Date = Date()) -> String? {
        guard let days = remainingDays(expiresAt: expiresAt, now: now) else { return nil }
        if let total = acquiredDays(expiresAt: expiresAt, periodStart: periodStart),
           total > days,
           appleMonthDays.contains(total) {
            return days == 1 ? "1 jour restant sur \(total)" : "\(days) jours restants sur \(total)"
        }
        return days == 1 ? "1 jour restant" : "\(days) jours restants"
    }

    private static func shortRemainingLabel(
        remaining: TimeInterval,
        expiresAt: Date,
        periodStart: Date?,
        now: Date
    ) -> String {
        var totalMinutes = Int(ceil(remaining / 60))
        if totalMinutes < 1 { totalMinutes = 1 }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        let core = shortDurationCore(hours: hours, minutes: minutes)
        let suffix = shortRemainingSuffix(hours: hours, minutes: minutes)

        if let periodStart, periodStart < expiresAt {
            let total = expiresAt.timeIntervalSince(periodStart)
            if total > remaining, total < oneDay {
                let totalMinutesAll = max(1, Int(ceil(total / 60)))
                let totalLabel = shortDurationCore(
                    hours: totalMinutesAll / 60,
                    minutes: totalMinutesAll % 60
                )
                return "\(core) \(suffix) sur \(totalLabel)"
            }
        }

        return "\(core) \(suffix)"
    }

    private static func shortDurationCore(hours: Int, minutes: Int) -> String {
        switch (hours, minutes) {
        case (0, 1): return "1 min"
        case (0, let m): return "\(m) min"
        case (1, 0): return "1 h"
        case (1, let m): return "1 h \(m) min"
        case (let h, 0): return "\(h) h"
        case (let h, let m): return "\(h) h \(m) min"
        }
    }

    private static func shortRemainingSuffix(hours: Int, minutes: Int) -> String {
        let feminine = (hours == 0 && minutes == 1) || (hours == 1 && minutes == 0)
        return feminine ? "restante" : "restantes"
    }
}

/// Mémorise le début de période pour les octrois manuels / extensions admin.
enum ConnectPlusPeriodTracker {
    private static func startKey(userId: String) -> String { "connect_plus_period_start_\(userId)" }
    private static func endKey(userId: String) -> String { "connect_plus_period_end_\(userId)" }

    static func sync(userId: String, expiresAt: Date?, storeKitPeriodStart: Date?, now: Date = Date()) {
        let defaults = UserDefaults.standard
        guard let expiresAt, expiresAt > now else {
            defaults.removeObject(forKey: startKey(userId: userId))
            defaults.removeObject(forKey: endKey(userId: userId))
            return
        }

        let newEnd = expiresAt.timeIntervalSince1970

        if let storeKitPeriodStart, storeKitPeriodStart < expiresAt {
            let spanDays = Calendar.current.dateComponents([.day], from: storeKitPeriodStart, to: expiresAt).day ?? 0
            let start = spanDays > 31
                ? ConnectPlusPeriod.calendarMonthStart(before: expiresAt)
                : storeKitPeriodStart
            defaults.set(start.timeIntervalSince1970, forKey: startKey(userId: userId))
            defaults.set(newEnd, forKey: endKey(userId: userId))
            return
        }

        let cachedEnd = defaults.object(forKey: endKey(userId: userId)) as? TimeInterval
        let cachedStartInterval = defaults.object(forKey: startKey(userId: userId)) as? TimeInterval
        let cachedStart = cachedStartInterval.map { Date(timeIntervalSince1970: $0) }

        // Recalcule toujours un début cohérent (répare les anciens resets à `now`).
        let resolvedStart = ConnectPlusPeriod.resolvedPeriodStart(
            expiresAt: expiresAt,
            periodStart: cachedStart,
            now: now
        )

        // Même fin (±2 min) ou simple extension : on met à jour la fin et
        // on corrige le start s'il était invalide.
        if let cachedEnd, abs(cachedEnd - newEnd) < 120 || newEnd > cachedEnd {
            defaults.set(newEnd, forKey: endKey(userId: userId))
            defaults.set(resolvedStart.timeIntervalSince1970, forKey: startKey(userId: userId))
            return
        }

        // Premier sync / fin raccourcie : estimer le début (période mensuelle),
        // pas `now` — sinon la jauge reste pleine à chaque lancement.
        defaults.set(resolvedStart.timeIntervalSince1970, forKey: startKey(userId: userId))
        defaults.set(newEnd, forKey: endKey(userId: userId))
    }

    static func periodStart(userId: String) -> Date? {
        guard let interval = UserDefaults.standard.object(forKey: startKey(userId: userId)) as? TimeInterval else {
            return nil
        }
        return Date(timeIntervalSince1970: interval)
    }
}

// MARK: - ConnectPlusMembershipCard

/// Carte statut / upsell CONNECT+ (accueil compact, profil détaillé).
struct ConnectPlusMembershipCard: View {
    enum Style {
        case homeBanner
        case profileSection
    }

    let style: Style
    var onRequestLogin: (() -> Void)? = nil
    var onRequestRegister: (() -> Void)? = nil
    /// Si fourni, appelé au tap sur la ligne guest (le parent gère la modale).
    /// Si nil, la modale interne de secours est utilisée.
    var onGuestTap: (() -> Void)? = nil

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var store = ConnectPlusStore.shared
    @State private var showGuestAuthOptions = false
    @State private var recentSubscribers: [ConnectPlusSupporter] = []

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
        return "Valide jusqu'au \(formatted)"
    }

    private var rawPeriodStart: Date? {
        store.periodStartAt ?? auth.currentUser.flatMap {
            ConnectPlusPeriodTracker.periodStart(userId: $0.id)
        }
    }

    private var effectivePeriodStart: Date? {
        guard let effectiveExpiresAt else { return rawPeriodStart }
        return ConnectPlusPeriod.resolvedPeriodStart(
            expiresAt: effectiveExpiresAt,
            periodStart: rawPeriodStart
        )
    }

    private var subscriptionProgress: Double? {
        ConnectPlusPeriod.remainingProgress(expiresAt: effectiveExpiresAt, periodStart: rawPeriodStart)
    }

    private var remainingTimeLabel: String? {
        ConnectPlusPeriod.remainingTimeLabel(expiresAt: effectiveExpiresAt, periodStart: effectivePeriodStart)
    }

    private var showsSubDayCountdown: Bool {
        guard let effectiveExpiresAt, effectiveExpiresAt > Date() else { return false }
        return effectiveExpiresAt.timeIntervalSince(Date()) < ConnectPlusPeriod.oneDay
    }

    private var subscribePriceLabel: String {
        store.subscriptionPriceLabel
    }

    var body: some View {
        Group {
            switch style {
            case .homeBanner:
                homeCompactRow
            case .profileSection:
                if auth.isAuthenticated {
                    if isMember {
                        memberCard
                    } else {
                        promoCard
                    }
                }
            }
        }
        .padding(.horizontal, style == .homeBanner ? 20 : 0)
        .authRequiredAlert(
            isPresented: $showGuestAuthOptions,
            title: "Accédez à CONNECT+",
            message: "Connectez-vous ou créez un compte pour découvrir et vous abonner à CONNECT+.",
            icon: ConnectPlusIcon.subscription,
            accentColor: .orange,
            onSignIn: { onRequestLogin?() },
            onRegister: { onRequestRegister?() }
        )
        .task {
            if let userId = auth.currentUser?.id {
                await auth.loadProfile(userId: userId)
            }
            await store.refreshStatus()
            let real = (try? await SupabaseService.shared.fetchConnectPlusSupporters()) ?? []
            recentSubscribers = ConnectPlusSyntheticSupporters.displayList(merging: real)
        }
    }

    // MARK: - Accueil (une ligne, discret)

    @ViewBuilder
    private var homeCompactRow: some View {
        if auth.isAuthenticated {
            if isMember {
                homeMemberRow
            } else {
                homeSubscribeRow
            }
        } else {
            homeGuestRow
        }
    }

    @ViewBuilder
    private var homeRemainingTimeLabel: some View {
        if showsSubDayCountdown {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let label = ConnectPlusPeriod.remainingTimeLabel(
                    expiresAt: effectiveExpiresAt,
                    periodStart: effectivePeriodStart,
                    now: context.date
                ) {
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } else if let remainingTimeLabel {
            Text(remainingTimeLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var supportersCountLabel: some View {
        let count = recentSubscribers.count
        return Group {
            if count > 0 {
                (
                    Text("+\(count)")
                        .fontWeight(.bold)
                        .foregroundColor(.orange)
                    + Text(" personnes ont rejoint")
                        .foregroundColor(.secondary)
                )
                .font(.caption2)
                .lineLimit(1)
            }
        }
    }

    private var homeMemberRow: some View {
        NavigationLink {
            ConnectPlusView()
        } label: {
            homeCardShell(strokeOpacity: 0.3, socialProof: .ticker) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: ConnectPlusIcon.member)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .orange)
                            .font(.system(size: 16))

                        Text("CONNECT+")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 0)

                        homeRemainingTimeLabel

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    if let subscriptionProgress {
                        FlatPeriodGauge(progress: subscriptionProgress)
                    }

                    supportersCountLabel
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
        }
        .buttonStyle(.plain)
    }

    private var homeSubscribeRow: some View {
        NavigationLink {
            ConnectPlusView()
        } label: {
            homeCardShell(strokeOpacity: 0.25, socialProof: .ticker) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: ConnectPlusIcon.subscription)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 15))

                        Text("CONNECT+")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 0)

                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(subscribePriceLabel)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.orange)
                            Text("/mois")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 16) {
                        connectPlusPerks
                    }

                    supportersCountLabel
                }
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 10)
            }
        }
        .buttonStyle(.plain)
    }

    private var homeGuestRow: some View {
        Button {
            if let onGuestTap { onGuestTap() } else { showGuestAuthOptions = true }
        } label: {
            homeCardShell(strokeOpacity: 0.25, socialProof: .ticker) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: ConnectPlusIcon.subscription)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 15))

                        Text("CONNECT+")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 0)

                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(subscribePriceLabel)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.orange)
                            Text("/mois")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 16) {
                        connectPlusPerks
                    }

                    supportersCountLabel
                }
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 10)
            }
        }
        .buttonStyle(.plain)
    }

    /// Puces d'avantages affichées sous le titre quand l'utilisateur n'est pas abonné.
    private var connectPlusPerks: some View {
        Group {
            perkBadge(icon: "xmark.shield.fill", label: "Sans pub")
            perkBadge(icon: "moon.fill", label: "Mode sombre")
            perkBadge(icon: "bell.badge.fill", label: "Alerte bus")
        }
    }

    private func perkBadge(icon: String, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.orange)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private enum HomeSocialProof {
        case none
        /// Ticker des derniers inscrits.
        case ticker
    }

    private func homeCardShell<Content: View>(
        strokeOpacity: Double,
        socialProof: HomeSocialProof = .none,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let hasFooter = socialProof == .ticker && recentSubscribers.count > 1

        return VStack(spacing: 0) {
            content()

            if hasFooter {
                SubscriberTickerFooter(subscribers: recentSubscribers)
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(strokeOpacity), lineWidth: 0.5)
        )
    }

    // MARK: - Profil (lien vers la page)

    private var memberCard: some View {
        profileConnectPlusLink(
            icon: ConnectPlusIcon.member,
            subtitle: expiryDetailText ?? "Membre actif · voir les avantages",
            trailing: "Voir"
        )
    }

    private var promoCard: some View {
        profileConnectPlusLink(
            icon: ConnectPlusIcon.subscription,
            subtitle: "Comparer Basique vs CONNECT+ · \(subscribePriceLabel)/mois",
            trailing: "Découvrir"
        )
    }

    private func profileConnectPlusLink(icon: String, subtitle: String, trailing: String) -> some View {
        NavigationLink {
            ConnectPlusView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 22))
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text("CONNECT+")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                Text(trailing)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.orange.opacity(isMember ? 0.3 : 0.18), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Flat period gauge

/// Jauge période CONNECT+ — flat design (track + fill rectangulaires, sans capsule).
struct FlatPeriodGauge: View {
    let progress: Double
    var height: CGFloat = 6
    var trackColor: Color = Color.orange.opacity(0.14)
    var fillColor: Color = .orange

    private var clamped: Double {
        min(1, max(0, progress))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fillW = max(clamped > 0 ? height : 0, w * clamped)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(trackColor)

                Rectangle()
                    .fill(fillColor)
                    .frame(width: fillW)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        .accessibilityLabel("Progression de l'abonnement")
        .accessibilityValue("\(Int((clamped * 100).rounded())) pour cent restant")
    }
}

// MARK: - Subscriber ticker footer

private struct SubscriberTickerFooter: View {
    let subscribers: [ConnectPlusSupporter]

    @State private var shuffled: [ConnectPlusSupporter] = []
    @State private var currentIndex: Int = 0
    @State private var tickerTimer: Timer?

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.2)

            HStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 18, height: 18)
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                }

                Group {
                    if !shuffled.isEmpty {
                        let name = shuffled[currentIndex % shuffled.count].displayName
                        HStack(spacing: 0) {
                            Text(name)
                                .fontWeight(.semibold)
                                .foregroundColor(.primary)
                            Text(" est abonné à CONNECT+")
                                .foregroundColor(.secondary)
                        }
                        .font(.caption2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .id(currentIndex)
                        .transition(
                            .asymmetric(
                                insertion: .push(from: .bottom),
                                removal: .push(from: .top)
                            )
                        )
                    }
                }
                .animation(.easeInOut(duration: 0.55), value: currentIndex)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(Color.orange.opacity(0.07))
        .onAppear { startTicker() }
        .onChange(of: subscribers.map(\.id)) { _ in
            startTicker()
        }
        .onDisappear { tickerTimer?.invalidate() }
    }

    private func startTicker() {
        shuffled = subscribers.shuffled()
        currentIndex = 0
        tickerTimer?.invalidate()
        guard shuffled.count > 1 else { return }
        tickerTimer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: true) { _ in
            withAnimation(.easeInOut(duration: 0.55)) {
                currentIndex += 1
            }
        }
    }
}
