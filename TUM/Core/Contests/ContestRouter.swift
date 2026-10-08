import Foundation
import Combine

/// Keeps an invitation intact while the app launches or the user signs in.
@MainActor
final class ContestRouter: ObservableObject {
    static let shared = ContestRouter()
    private static let pendingKey = "contests.pendingInvitationURL"
    private let defaults: UserDefaults

    struct Destination: Identifiable {
        let id = UUID()
        let contestID: String?
        let referralCode: String?
    }

    @Published private(set) var destination: Destination?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: Self.pendingKey),
           let url = URL(string: saved), let invitation = ContestInvitation.parse(url) {
            destination = Destination(contestID: invitation.contestID, referralCode: invitation.referralCode)
        }
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let invitation = ContestInvitation.parse(url) else { return false }
        if destination?.contestID == invitation.contestID,
           destination?.referralCode == invitation.referralCode { return true }
        defaults.set(url.absoluteString, forKey: Self.pendingKey)
        destination = Destination(contestID: invitation.contestID, referralCode: invitation.referralCode)
        return true
    }

    func show(contestID: String? = nil) {
        defaults.removeObject(forKey: Self.pendingKey)
        destination = Destination(contestID: contestID, referralCode: nil)
    }

    func dismiss(ifMatching id: UUID) {
        guard destination?.id == id else { return }
        dismiss()
    }

    func dismiss() {
        destination = nil
        defaults.removeObject(forKey: Self.pendingKey)
    }
}
