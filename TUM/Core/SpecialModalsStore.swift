import Foundation
import Combine

/// Campagnes de modales spéciales (ex. Facebook) contrôlées depuis l’admin.
@MainActor
final class SpecialModalsStore: ObservableObject {
    static let shared = SpecialModalsStore()

    @Published private(set) var facebook: SpecialModal?
    @Published private(set) var lastRefreshAt: Date?

    private init() {}

    func refresh() async {
        do {
            facebook = try await SpecialModalsAPI.load(id: SpecialModalID.facebookFollow)
            lastRefreshAt = Date()
        } catch {
            // Silencieux : pas de table / réseau → on n’affiche pas la modale.
            facebook = nil
        }
    }
}

// MARK: - Facebook follow (campagne remote)

enum FacebookFollowPromoStore {
    private static let seenCampaignKey = "facebookFollowPromoSeenCampaign"

    @MainActor
    static var shouldShow: Bool {
        guard let campaign = SpecialModalsStore.shared.facebook else { return false }
        guard campaign.isActive, campaign.campaignVersion > 0 else { return false }
        let seen = UserDefaults.standard.integer(forKey: seenCampaignKey)
        return campaign.campaignVersion > seen
    }

    @MainActor
    static func markSeen() {
        let version = SpecialModalsStore.shared.facebook?.campaignVersion ?? 0
        guard version > 0 else { return }
        UserDefaults.standard.set(version, forKey: seenCampaignKey)
    }

    #if DEBUG
    static func resetForTesting() {
        UserDefaults.standard.removeObject(forKey: seenCampaignKey)
    }
    #endif
}
