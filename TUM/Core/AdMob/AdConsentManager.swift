import UIKit
import UserMessagingPlatform
import GoogleMobileAds

extension Notification.Name {
    static let adConsentDidChange = Notification.Name("adConsentDidChange")
}

/// Lecture TCF (IAB) écrite par l'UMP dans UserDefaults — critères Google : purposes 1, 3 et 4 pour la personnalisation.
enum AdTCFConsent {
    private static let gdprAppliesKey = "IABTCF_gdprApplies"
    private static let purposeConsentsKey = "IABTCF_PurposeConsents"

    /// Pubs non personnalisées : refus total, ou consentement sans purposes 1+3+4 (cas majoritaire en EEE).
    static var shouldUseNonPersonalizedAds: Bool {
        let info = ConsentInformation.shared

        if info.consentStatus == .notRequired {
            return false
        }
        if !info.canRequestAds {
            return true
        }
        guard gdprApplies else {
            return false
        }

        guard let purposeConsents = UserDefaults.standard.string(forKey: purposeConsentsKey),
              !purposeConsents.isEmpty
        else {
            // EEE avec consentement mais sans chaîne TCF : rester conservateur.
            return true
        }

        return !hasGooglePersonalizedAdsConsent(purposeConsents: purposeConsents)
    }

    private static var gdprApplies: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: gdprAppliesKey) != nil {
            return defaults.integer(forKey: gdprAppliesKey) == 1
        }
        return defaults.string(forKey: gdprAppliesKey) == "1"
    }

    /// Google : purposes 1 (stockage), 3 (profil) et 4 (sélection personnalisée) requis.
    private static func hasGooglePersonalizedAdsConsent(purposeConsents: String) -> Bool {
        for index in [0, 2, 3] {
            guard purposeConsents.count > index else { return false }
            let char = purposeConsents[purposeConsents.index(purposeConsents.startIndex, offsetBy: index)]
            if char != "1" { return false }
        }
        return true
    }
}

/// Fabrique de requêtes AdMob (hors MainActor — utilisable depuis UIViewRepresentable).
enum AdMobRequestFactory {
    static func makeRequest() -> Request {
        let request = Request()
        if AdTCFConsent.shouldUseNonPersonalizedAds {
            let extras = Extras()
            extras.additionalParameters = ["npa": "1"]
            request.register(extras)
        }
        return request
    }
}

/// Consentement publicitaire Google (UMP) — requis par AdMob pour l'EEE/Royaume-Uni.
@MainActor
final class AdConsentManager: ObservableObject {
    static let shared = AdConsentManager()

    @Published private(set) var canRequestAds = false
    @Published private(set) var isPrivacyOptionsRequired = false
    @Published private(set) var consentStatus: ConsentStatus = .unknown
    @Published private(set) var usesNonPersonalizedAds = false
    @Published private(set) var hasCompletedInitialGathering = false
    @Published private(set) var presentationError: String?

    private var isGatheringConsent = false

    private init() {
        syncFromSDK()
    }

    var canShowAds: Bool {
        Config.adsEnabled
            && hasCompletedInitialGathering
            && !ConnectPlusStore.shared.hasConnectPlusAccess
    }

    /// Afficher l'entrée « modifier les pubs » (EEE/UK, consentement déjà donné ou modifiable).
    var canManageAdPreferences: Bool {
        guard Config.adsEnabled else { return false }
        return isPrivacyOptionsRequired || consentStatus == .obtained || consentStatus == .required
    }

    func clearPresentationError() {
        presentationError = nil
    }

    /// À appeler une fois par session, avant `MobileAds.shared.start`.
    func gatherConsentIfNeeded() async {
        guard Config.adsEnabled else {
            hasCompletedInitialGathering = true
            return
        }
        guard !isGatheringConsent else { return }

        isGatheringConsent = true
        defer {
            isGatheringConsent = false
            hasCompletedInitialGathering = true
        }

        do {
            try await requestConsentInfoUpdate()
            await presentConsentFormIfRequired()
        } catch {
            print("⚠️ UMP consent update:", error.localizedDescription)
        }

        refreshState()
        #if DEBUG
        logDebugStatus(context: "gatherConsentIfNeeded")
        #endif
    }

    /// Rafraîchit l'état UMP avant d'afficher les réglages (menu, Mes données).
    func refreshForSettings() async {
        guard Config.adsEnabled else { return }
        do {
            try await requestConsentInfoUpdate()
        } catch {
            print("⚠️ UMP settings refresh:", error.localizedDescription)
        }
        refreshState(notifyEvenIfUnchanged: true)
        #if DEBUG
        logDebugStatus(context: "refreshForSettings")
        #endif
    }

    /// Ouvre le formulaire UMP pour modifier les choix publicitaires.
    func presentPrivacyOptionsForm() {
        Task { @MainActor in
            presentationError = nil
            await refreshForSettings()

            if isPrivacyOptionsRequired, await tryPresentPrivacyOptionsForm() {
                return
            }

            if await tryPresentLoadedConsentForm() {
                return
            }

            presentationError =
                "Impossible d'afficher le formulaire. Vérifiez votre connexion, ou activez « Modifier le consentement » dans AdMob → Confidentialité et messages."
        }
    }

    private func tryPresentPrivacyOptionsForm() async -> Bool {
        await withCheckedContinuation { continuation in
            // nil = le SDK choisit le view controller le plus haut (recommandé).
            ConsentForm.presentPrivacyOptionsForm(from: nil) { error in
                Task { @MainActor in
                    if let error {
                        print("⚠️ UMP privacy options:", error.localizedDescription)
                    }
                    self.refreshState()
                    continuation.resume(returning: error == nil)
                }
            }
        }
    }

    private func tryPresentLoadedConsentForm() async -> Bool {
        await withCheckedContinuation { continuation in
            ConsentForm.load { form, error in
                Task { @MainActor in
                    guard let form, error == nil else {
                        if let error {
                            print("⚠️ UMP form load:", error.localizedDescription)
                        }
                        continuation.resume(returning: false)
                        return
                    }

                    form.present(from: nil) { presentError in
                        Task { @MainActor in
                            if let presentError {
                                print("⚠️ UMP form present:", presentError.localizedDescription)
                            }
                            self.refreshState()
                            continuation.resume(returning: presentError == nil)
                        }
                    }
                }
            }
        }
    }

    private func tryPresentConsentFormIfRequired() async -> Bool {
        await withCheckedContinuation { continuation in
            ConsentForm.loadAndPresentIfRequired(from: nil) { error in
                Task { @MainActor in
                    if let error {
                        print("⚠️ UMP loadAndPresentIfRequired:", error.localizedDescription)
                    }
                    self.refreshState()
                    continuation.resume(returning: error == nil)
                }
            }
        }
    }

    private func requestConsentInfoUpdate() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let parameters = RequestParameters()
            #if DEBUG
            if Config.umpDebugEEA {
                let debugSettings = DebugSettings()
                debugSettings.geography = .EEA
                parameters.debugSettings = debugSettings
            }
            #endif

            ConsentInformation.shared.requestConsentInfoUpdate(with: parameters) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func presentConsentFormIfRequired() async {
        _ = await tryPresentConsentFormIfRequired()
    }

    private func refreshState(notifyEvenIfUnchanged: Bool = false) {
        let previousCanRequest = canRequestAds
        let previousNonPersonalized = usesNonPersonalizedAds
        syncFromSDK()

        let consentModeChanged = previousCanRequest != canRequestAds
            || previousNonPersonalized != usesNonPersonalizedAds
        guard notifyEvenIfUnchanged || consentModeChanged else { return }
        NotificationCenter.default.post(name: .adConsentDidChange, object: nil)
    }

    private func syncFromSDK() {
        canRequestAds = ConsentInformation.shared.canRequestAds
        consentStatus = ConsentInformation.shared.consentStatus
        isPrivacyOptionsRequired =
            ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        usesNonPersonalizedAds =
            hasCompletedInitialGathering && AdTCFConsent.shouldUseNonPersonalizedAds
        applyPublisherPrivacyPersonalizationState()
    }

    private func applyPublisherPrivacyPersonalizationState() {
        guard Config.adsEnabled else { return }
        MobileAds.shared.requestConfiguration.publisherPrivacyPersonalizationState =
            usesNonPersonalizedAds ? .disabled : .enabled
    }

    #if DEBUG
    private func logDebugStatus(context: String) {
        let info = ConsentInformation.shared
        let form = switch info.formStatus {
        case .unknown: "unknown"
        case .available: "available"
        case .unavailable: "unavailable"
        @unknown default: "?"
        }
        let privacy = switch info.privacyOptionsRequirementStatus {
        case .unknown: "unknown"
        case .required: "required"
        case .notRequired: "notRequired"
        @unknown default: "?"
        }
        print("""
        ✅ UMP [\(context)]
           consentStatus: \(consentStatus)
           formStatus: \(form)
           canRequestAds: \(canRequestAds)
           pubs non perso (npa): \(usesNonPersonalizedAds)
           privacyOptions: \(privacy)
           canShowAds: \(canShowAds)
           debugEEA: \(Config.umpDebugEEA)
        """)
    }
    #endif
}
