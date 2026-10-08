import Foundation
import StoreKit
import UIKit

/// Affiche la popup native iOS « Vous aimez cette app ? » (StoreKit)
/// après un usage régulier. Apple limite la fréquence d'affichage (~3×/an).
@MainActor
final class AppReviewStore {
    static let shared = AppReviewStore()

    private enum Keys {
        static let launchCount = "app_review_launch_count"
        static let totalActiveSeconds = "app_review_total_active_seconds"
        static let lastRequestDate = "app_review_last_request_date"
        static let requestCount = "app_review_request_count"
    }

    private let minLaunches = 3
    private let minTotalActiveSeconds: TimeInterval = 120
    private let minCurrentSessionSeconds: TimeInterval = 45
    private let daysBetweenRequests: TimeInterval = 90
    private let maxRequestCount = 3

    private var sessionStart: Date?
    private var eligibilityTask: Task<Void, Never>?

    private init() {}

    // MARK: - Lifecycle

    func recordLaunch() {
        let count = UserDefaults.standard.integer(forKey: Keys.launchCount) + 1
        UserDefaults.standard.set(count, forKey: Keys.launchCount)
        scheduleEligibilityCheck()
    }

    func sceneDidBecomeActive() {
        sessionStart = Date()
        scheduleEligibilityCheck()
    }

    func sceneDidBecomeInactive() {
        accumulateSessionTime()
        eligibilityTask?.cancel()
        eligibilityTask = nil
    }

    // MARK: - Internal

    private func scheduleEligibilityCheck() {
        eligibilityTask?.cancel()
        eligibilityTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(minCurrentSessionSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            requestReviewIfEligible()
        }
    }

    private func requestReviewIfEligible() {
        guard requestCount < maxRequestCount else { return }
        guard !isBlockedByOtherOverlays else { return }

        let launches = UserDefaults.standard.integer(forKey: Keys.launchCount)
        let totalSeconds = UserDefaults.standard.double(forKey: Keys.totalActiveSeconds)
        let currentSessionSeconds = activeSessionDuration

        guard launches >= minLaunches else { return }
        guard totalSeconds + currentSessionSeconds >= minTotalActiveSeconds else { return }
        guard currentSessionSeconds >= minCurrentSessionSeconds else { return }
        guard daysSinceLastRequest >= daysBetweenRequests else { return }

        markRequestAttempted()
        requestNativeAppStoreReview()
    }

    private var isBlockedByOtherOverlays: Bool {
        RgpdConsentStore.shared.isBannerVisible
            || HomeOnboardingStore.shouldShow
            || WhatsNewStore.shouldShow
    }

    private var activeSessionDuration: TimeInterval {
        guard let sessionStart else { return 0 }
        return Date().timeIntervalSince(sessionStart)
    }

    private var requestCount: Int {
        UserDefaults.standard.integer(forKey: Keys.requestCount)
    }

    private var daysSinceLastRequest: TimeInterval {
        guard let last = UserDefaults.standard.object(forKey: Keys.lastRequestDate) as? Date else {
            return .infinity
        }
        return Date().timeIntervalSince(last) / 86_400
    }

    private func accumulateSessionTime() {
        guard let sessionStart else { return }
        let elapsed = Date().timeIntervalSince(sessionStart)
        guard elapsed > 0 else { return }
        let total = UserDefaults.standard.double(forKey: Keys.totalActiveSeconds) + elapsed
        UserDefaults.standard.set(total, forKey: Keys.totalActiveSeconds)
        self.sessionStart = nil
    }

    private func markRequestAttempted() {
        UserDefaults.standard.set(Date(), forKey: Keys.lastRequestDate)
        UserDefaults.standard.set(requestCount + 1, forKey: Keys.requestCount)
    }

    private func requestNativeAppStoreReview() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }

        AppStore.requestReview(in: scene)
    }
}
