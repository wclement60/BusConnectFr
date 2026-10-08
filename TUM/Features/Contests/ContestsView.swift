import SwiftUI
import UIKit

/// Native contest participation. Opening an invitation only prefills the code;
/// accepting the rules and submitting are always separate user actions.
@MainActor
struct ContestsView: View {
    private let initialContestID: String?
    private let initialReferralCode: String?

    @ObservedObject private var contests = ContestStore.shared
    @ObservedObject private var auth = AuthStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedID: String?
    @State private var referralDraft: String
    @State private var rulesAccepted = false
    @State private var ageAttested = false
    @State private var now = Date()
    @State private var isVisible = false
    @State private var authDestination: ContestAuthDestination?
    @State private var showRules = false
    @State private var entry: ContestEntry?
    @State private var entryOwnerID: String?
    @State private var entryContestID: String?
    @State private var entryLoading = false
    @State private var entryError: String?
    @State private var submissionError: String?
    @State private var isSubmitting = false
    @State private var entryRequestID = UUID()
    @State private var submissionID = UUID()
    @State private var didCopyCode = false
    @FocusState private var isCodeFocused: Bool

    init(contestID: String? = nil, referralCode: String? = nil) {
        initialContestID = contestID
        initialReferralCode = referralCode
        _selectedID = State(initialValue: contestID)
        _referralDraft = State(initialValue: Self.normalizedCode(referralCode ?? ""))
    }

    private var visibleContests: [Contest] {
        guard contests.error == nil else { return [] }
        return contests.contests.filter { $0.phase(at: now) != .hidden }.sorted {
            let left = phaseOrder($0.phase(at: now))
            let right = phaseOrder($1.phase(at: now))
            return left == right ? $0.startsAt > $1.startsAt : left < right
        }
    }

    private var selectedContest: Contest? { visibleContests.first { $0.id == selectedID } }
    private var accountID: String? { auth.isAuthenticated ? auth.currentUser?.id : nil }
    private var hasLoadedEntry: Bool {
        accountID != nil && entryOwnerID == accountID && entryContestID == selectedID && entryError == nil
    }
    private var pollIdentity: String {
        [selectedID ?? "list", accountID ?? "guest", scenePhase == .active ? "active" : "inactive", isVisible ? "visible" : "hidden", authDestination == nil ? "contest" : "auth"].joined(separator: "|")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let selectedID {
                    detailContent(for: selectedID)
                } else {
                    listContent
                }
            }
            .frame(maxWidth: 680)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(selectedID == nil ? "Jeux concours" : "Le concours")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refreshContent() }
        .task(id: pollIdentity) { await pollWhileVisible() }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            entryRequestID = UUID()
        }
        .onChange(of: accountID) { _, newValue in
            resetParticipationState()
            if newValue != nil { authDestination = nil }
        }
        .onChange(of: initialContestID) { _, _ in applyInvitation() }
        .onChange(of: initialReferralCode) { _, _ in applyInvitation() }
        .onChange(of: selectedContest?.rulesText) { _, _ in rulesAccepted = false }
        .onChange(of: selectedContest?.minAge) { _, _ in ageAttested = false }
        .sheet(item: $authDestination, onDismiss: {
            Task { await refreshContent() }
        }) { destination in
            NavigationStack {
                AuthView(opensRegister: destination == .register)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Fermer") { authDestination = nil }
                        }
                    }
            }
        }
        .sheet(isPresented: $showRules) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let contest = selectedContest {
                            Text(contest.title).font(.title2.bold())
                            Text(contest.rulesText).font(.body).textSelection(.enabled)
                        } else {
                            Text("Ce concours n’est plus disponible.")
                        }
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .navigationTitle("Règlement")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fermer") { showRules = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var listContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "gift.fill")
                .font(.system(size: 32))
                .foregroundStyle(ContestStyle.gradient)
                .accessibilityHidden(true)
            Text("Des surprises à gagner").font(.largeTitle.bold())
            Text("Participez avec votre compte Bus Connect et invitez vos proches pour augmenter vos chances.")
                .foregroundStyle(.secondary)
        }
        if let error = contests.error {
            messageCard(title: "Concours indisponibles", message: error, symbol: "wifi.exclamationmark", retry: true)
        } else if visibleContests.isEmpty {
            if contests.isLoading {
                ProgressView("Chargement des concours…").frame(maxWidth: .infinity).padding(32)
            } else {
                messageCard(title: "À bientôt pour un nouveau concours", message: "Aucun jeu concours n’est disponible pour le moment. Revenez prochainement.", symbol: "gift")
            }
        } else {
            VStack(spacing: 14) {
                ForEach(visibleContests) { contest in
                    Button { selectContest(contest.id) } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            ContestPhaseBadge(phase: contest.phase(at: now))
                            HStack(alignment: .top, spacing: 12) {
                                Text(contest.title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            Text(contest.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                            Text(listDate(contest)).font(.caption).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                        .contentShape(RoundedRectangle(cornerRadius: 22))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Ouvrir les détails du concours")
                }
            }
        }
    }

    @ViewBuilder
    private func detailContent(for id: String) -> some View {
        Button {
            selectedID = nil
            referralDraft = ""
            resetParticipationState()
        } label: {
            Label("Tous les concours", systemImage: "arrow.left")
                .font(.subheadline.weight(.semibold))
        }
        .disabled(isSubmitting)

        if let contest = selectedContest {
            VStack(alignment: .leading, spacing: 14) {
                ContestPhaseBadge(phase: contest.phase(at: now))
                Text(contest.title).font(.largeTitle.bold()).textSelection(.enabled)
                if let imageURL = contest.imageURL, let url = URL(string: imageURL), url.scheme == "https" {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFit()
                        case .failure:
                            Label("L’affiche est momentanément indisponible", systemImage: "photo")
                                .font(.caption).foregroundStyle(.secondary).padding(24)
                        default:
                            ProgressView().frame(maxWidth: .infinity).frame(height: 180)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .accessibilityLabel("Affiche du concours \(contest.title)")
                }
                Text(contest.description).font(.body).textSelection(.enabled)
                VStack(alignment: .leading, spacing: 8) {
                    Label("Début : \(Self.dateLabel(contest.startsAt))", systemImage: "calendar")
                    Label("Fin : \(Self.dateLabel(contest.endsAt))", systemImage: "clock")
                    Text("Dates et heures de Paris").font(.caption)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            participationSection(contest)
            referralExplanation(contest)
            VStack(alignment: .leading, spacing: 12) {
                Text("Règlement du jeu concours").font(.title3.bold())
                Text("À partir de \(contest.minAge) ans. La participation est réservée aux comptes Bus Connect, selon les conditions du règlement.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button { showRules = true } label: {
                    Label("Lire le règlement complet", systemImage: "doc.text")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
            }
        } else if let error = contests.error {
            messageCard(title: "Concours indisponible", message: error, symbol: "wifi.exclamationmark", retry: true)
        } else if contests.isLoading {
            ProgressView("Chargement du concours…").frame(maxWidth: .infinity).padding(32)
        } else {
            messageCard(title: "Ce concours n’est pas disponible", message: "Il a peut-être été masqué. Retrouvez les autres jeux concours dans la liste.", symbol: "gift")
        }
    }

    @ViewBuilder
    private func participationSection(_ contest: Contest) -> some View {
        let phase = contest.phase(at: now)
        if accountID == nil {
            VStack(alignment: .leading, spacing: 14) {
                Label("Votre compte Bus Connect", systemImage: "person.crop.circle")
                    .font(.title3.bold())
                Text(phase == .ended ? "Connectez-vous pour retrouver votre participation et vos parrainages." : "Connectez-vous ou créez un compte pour participer. Votre code d’invitation sera conservé pendant la connexion.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if !referralDraft.isEmpty && phase != .ended {
                    Label("Code d’invitation : \(referralDraft)", systemImage: "person.2")
                        .font(.subheadline.weight(.medium)).textSelection(.enabled)
                }
                Button("Se connecter") { authDestination = .signIn }
                    .buttonStyle(ContestPrimaryButtonStyle())
                Button("Créer un compte") { authDestination = .register }
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .contestCard()
        } else if let error = entryError {
            messageCard(title: "Participation indisponible", message: error, symbol: "exclamationmark.circle", retry: true)
        } else if !hasLoadedEntry {
            ProgressView("Vérification de votre participation…")
                .frame(maxWidth: .infinity).padding(24).contestCard()
        } else if let entry {
            entrySummary(entry, contest: contest)
        } else if phase == .upcoming {
            messageCard(title: "Les participations ouvrent bientôt", message: "Rendez-vous le \(Self.dateLabel(contest.startsAt)) pour confirmer votre participation. Votre code d’invitation est conservé.", symbol: "calendar.badge.clock")
        } else if phase == .ended {
            messageCard(title: "Ce concours est terminé", message: "Les inscriptions sont closes depuis le \(Self.dateLabel(contest.endsAt)). Découvrez les autres concours dans la liste.", symbol: "flag.checkered")
        } else if phase == .open {
            entryForm(contest)
        }
    }

    private func entryForm(_ contest: Contest) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Votre participation").font(.title2.bold())
            Text("Validez votre inscription pour obtenir \(contest.entryPoints) \(contest.entryPoints == 1 ? "chance" : "chances").")
                .font(.subheadline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text("Code de parrainage (facultatif)").font(.subheadline.weight(.semibold))
                TextField("Ex. ABCDEF123456", text: $referralDraft)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.done)
                    .focused($isCodeFocused)
                    .onSubmit { isCodeFocused = false }
                    .onChange(of: referralDraft) { _, value in
                        let normalized = Self.normalizedCode(value)
                        if normalized != value { referralDraft = normalized }
                    }
                    .accessibilityLabel("Code de parrainage facultatif")
                Text("Le code d’un ami se renseigne lors de votre première participation à ce concours.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(isOn: $ageAttested) {
                Text("Je confirme avoir au moins \(contest.minAge) ans.").font(.subheadline)
            }
            Toggle(isOn: $rulesAccepted) {
                Text("J’ai lu et j’accepte le règlement de ce concours.").font(.subheadline)
            }
            Button("Lire le règlement") { isCodeFocused = false; showRules = true }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            if let submissionError {
                Label(submissionError, systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently)
            }
            Button {
                isCodeFocused = false
                Task { await enter(contest) }
            } label: {
                HStack {
                    if isSubmitting { ProgressView().tint(.white) }
                    Text(isSubmitting ? "Inscription en cours…" : "Je participe")
                }
            }
            .buttonStyle(ContestPrimaryButtonStyle())
            .disabled(!rulesAccepted || !ageAttested || isSubmitting || entryLoading || contests.isLoading || contest.phase(at: Date()) != .open)
            Text("Votre inscription et vos chances seront confirmées après validation.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(isSubmitting)
        .tint(ContestStyle.accent)
        .contestCard()
    }

    @ViewBuilder
    private func entrySummary(_ entry: ContestEntry, contest: Contest) -> some View {
        if entry.status != "valid" {
            messageCard(title: "Participation exclue", message: entry.disqualificationReason ?? "Cette participation a été exclue par l’organisateur et ne donne plus de chances.", symbol: "exclamationmark.shield")
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Label("Vous participez à ce concours", systemImage: "checkmark.seal.fill")
                    .font(.title3.bold()).foregroundStyle(.green)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 28) { entryStatistics(entry) }
                    VStack(alignment: .leading, spacing: 18) { entryStatistics(entry) }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Votre code de parrainage").font(.subheadline.weight(.semibold))
                    Text(entry.referralCode).font(.title3.monospaced().bold()).textSelection(.enabled)
                    if let referrer = entry.referredByCode {
                        Text("Vous avez été invité avec le code \(referrer).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if contest.phase(at: now) == .open {
                    ShareLink(item: ContestInvitation.shareURL(contestID: contest.id, referralCode: entry.referralCode), subject: Text(contest.title), message: Text("Rejoins-moi au jeu concours Bus Connect avec mon code \(entry.referralCode) !")) {
                        Label("Inviter mes proches", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ContestPrimaryButtonStyle())
                    Button {
                        UIPasteboard.general.string = entry.referralCode
                        didCopyCode = true
                    } label: {
                        Label(didCopyCode ? "Code copié" : "Copier mon code", systemImage: didCopyCode ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    Text("Votre ami doit confirmer sa participation avec votre code pour vous apporter des chances supplémentaires.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Vos chances et vos parrainages restent associés à ce concours. Chaque nouvelle édition possède son propre compteur.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .contestCard()
        }
    }

    @ViewBuilder
    private func entryStatistics(_ entry: ContestEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(entry.points)").font(.largeTitle.bold()).monospacedDigit()
            Text(entry.points == 1 ? "chance de gagner" : "chances de gagner").font(.subheadline).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("\(entry.referralCount)").font(.largeTitle.bold()).monospacedDigit()
            Text(entry.referralCount == 1 ? "ami participant" : "amis participants").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func referralExplanation(_ contest: Contest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Invitez vos proches", systemImage: "person.2.fill").font(.title3.bold())
            Text("\(contest.entryPoints) \(contest.entryPoints == 1 ? "chance" : "chances") à l’inscription + \(contest.referralPoints) \(contest.referralPoints == 1 ? "chance" : "chances") par ami inscrit à ce concours avec votre code.")
                .font(.subheadline)
            if let limit = contest.maxReferrals {
                Text("Jusqu’à \(limit) parrainages récompensés pour ce concours.").font(.caption).foregroundStyle(.secondary)
            }
            Text("Le simple partage du lien ne donne pas de point. Votre proche doit posséder un compte et valider sa participation.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func messageCard(title: String, message: String, symbol: String, retry: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            if retry {
                Button("Réessayer") { Task { await refreshContent() } }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contestCard()
    }

    // MARK: Refresh and identity safety

    private func selectContest(_ id: String) {
        selectedID = id
        referralDraft = id == initialContestID ? Self.normalizedCode(initialReferralCode ?? "") : ""
        resetParticipationState()
    }

    private func applyInvitation() {
        selectedID = initialContestID
        referralDraft = Self.normalizedCode(initialReferralCode ?? "")
        resetParticipationState()
    }

    private func resetParticipationState() {
        entryRequestID = UUID()
        submissionID = UUID()
        entry = nil
        entryOwnerID = nil
        entryContestID = nil
        entryLoading = false
        entryError = nil
        submissionError = nil
        isSubmitting = false
        rulesAccepted = false
        ageAttested = false
        didCopyCode = false
    }

    private func pollWhileVisible() async {
        guard isVisible, scenePhase == .active, authDestination == nil else { return }
        while !Task.isCancelled && isVisible && scenePhase == .active && authDestination == nil {
            await refreshContent()
            guard !Task.isCancelled else { return }
            let currentDate = Date()
            let nextBoundary = contests.contests.flatMap { [$0.startsAt, $0.endsAt] }.filter { $0 > currentDate }.min()
            let delay = min(30, max(0.05, nextBoundary?.timeIntervalSince(currentDate) ?? 30))
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    private func refreshContent() async {
        guard isVisible, scenePhase == .active else { return }
        now = Date()
        await contests.refresh()
        guard !Task.isCancelled else { return }
        now = Date()
        guard let contest = selectedContest, let owner = accountID, authDestination == nil else {
            entryRequestID = UUID()
            entry = nil
            entryOwnerID = nil
            entryContestID = nil
            entryLoading = false
            return
        }
        guard !isSubmitting else { return }
        let request = UUID()
        entryRequestID = request
        entryLoading = true
        do {
            let result = try await ContestService.shared.fetchEntry(contestID: contest.id)
            guard !Task.isCancelled, request == entryRequestID, owner == accountID, contest.id == selectedID, selectedContest != nil else { return }
            entry = result
            entryOwnerID = owner
            entryContestID = contest.id
            entryError = nil
            entryLoading = false
        } catch {
            guard !Task.isCancelled, request == entryRequestID, owner == accountID, contest.id == selectedID else { return }
            entry = nil
            entryOwnerID = nil
            entryContestID = nil
            entryLoading = false
            entryError = error.localizedDescription
        }
    }

    private func enter(_ contest: Contest) async {
        guard !isSubmitting, !entryLoading, !contests.isLoading, hasLoadedEntry, entry == nil, rulesAccepted, ageAttested,
              let owner = accountID, selectedID == contest.id,
              let current = selectedContest, current.phase(at: Date()) == .open,
              current.rulesText == contest.rulesText, current.minAge == contest.minAge else { return }
        let code = Self.normalizedCode(referralDraft)
        guard code.isEmpty || code.range(of: "^[A-Z0-9-]{1,64}$", options: .regularExpression) != nil else {
            submissionError = "Le code de parrainage ne peut contenir que des lettres, des chiffres et des tirets (64 caractères maximum)."
            return
        }
        let request = UUID()
        submissionID = request
        isSubmitting = true
        submissionError = nil
        do {
            let result = try await ContestService.shared.enter(contestID: contest.id, referralCode: code, acceptedRules: rulesAccepted, ageAttested: ageAttested)
            guard request == submissionID, owner == accountID, contest.id == selectedID else { return }
            entry = result
            entryOwnerID = owner
            entryContestID = contest.id
            entryLoading = false
            entryError = nil
            isSubmitting = false
            UIAccessibility.post(notification: .announcement, argument: "Votre participation est confirmée.")
            await contests.refresh()
            now = Date()
        } catch {
            guard request == submissionID, owner == accountID, contest.id == selectedID else { return }
            isSubmitting = false
            submissionError = error.localizedDescription
            // A timeout may follow a successful server insert; reload the entry
            // before exposing another submit action, and apply OFF/date changes.
            await refreshContent()
        }
    }

    private func phaseOrder(_ phase: ContestPhase) -> Int {
        switch phase { case .open: return 0; case .upcoming: return 1; case .ended: return 2; case .hidden: return 3 }
    }

    private func listDate(_ contest: Contest) -> String {
        switch contest.phase(at: now) {
        case .upcoming: return "Ouverture le \(Self.dateLabel(contest.startsAt))"
        case .open: return "Jusqu’au \(Self.dateLabel(contest.endsAt))"
        default: return "Terminé le \(Self.dateLabel(contest.endsAt))"
        }
    }

    private static func normalizedCode(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func dateLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "d MMMM yyyy à HH:mm"
        return formatter.string(from: date)
    }
}

private enum ContestAuthDestination: String, Identifiable {
    case signIn, register
    var id: String { rawValue }
}

private enum ContestStyle {
    static let accent = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    static let gradient = LinearGradient(colors: [accent, Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)], startPoint: .leading, endPoint: .trailing)
}

private struct ContestPhaseBadge: View {
    let phase: ContestPhase
    private var label: String {
        switch phase { case .open: return "Participations ouvertes"; case .upcoming: return "Prochainement"; case .ended: return "Terminé"; case .hidden: return "Indisponible" }
    }
    private var color: Color {
        switch phase { case .open: return .green; case .upcoming: return .blue; default: return .secondary }
    }
    var body: some View {
        Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct ContestPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 22).padding(.vertical, 14).padding(.horizontal, 16)
            .background(ContestStyle.gradient, in: RoundedRectangle(cornerRadius: 15))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

private extension View {
    func contestCard() -> some View {
        padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}
