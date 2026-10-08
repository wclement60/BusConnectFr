import Foundation
import Combine
import SwiftUI

@MainActor
final class ContestStore: ObservableObject {
    static let shared = ContestStore()

    @Published private var loadedContests: [Contest] = []
    @Published private var loadedFeatured: Contest?
    // Also guard reads before SwiftUI delivers the root auth-change subscription.
    var contests: [Contest] { accountContext == currentAccount() ? loadedContests : [] }
    var featured: Contest? { accountContext == currentAccount() ? loadedFeatured : nil }
    @Published private(set) var now = Date()
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    var hasVisibleContests: Bool { !contests.isEmpty }

    private let fetch: () async throws -> [Contest]
    private let clock: () -> Date
    private let currentAccount: @MainActor () -> ContestAccountContext
    private var accountContext: ContestAccountContext
    private var started = false
    private var active = false
    private var generation = 0
    private var requestID: UUID?
    private var fetchTask: Task<[Contest], Error>?
    private var pollingTask: Task<Void, Never>?
    private var boundaryTask: Task<Void, Never>?

    init(fetchContests: @escaping () async throws -> [Contest] = { try await ContestService.shared.fetchContests() }, clock: @escaping () -> Date = Date.init, account: @escaping @MainActor () -> ContestAccountContext = { .current }) {
        fetch = fetchContests
        self.clock = clock
        currentAccount = account
        accountContext = account()
    }

    func start() {
        guard !started else { return }
        handleAccountChange(currentAccount())
        started = true
        activate()
    }

    func stop() {
        started = false
        deactivate()
    }

    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active { if started { activate() } }
        else { deactivate() }
    }

    /// Called synchronously for login, logout and account switches, even in background.
    func handleAccountChange(_ context: ContestAccountContext) {
        guard context != accountContext else { return }
        let resume = active && started
        deactivate()
        accountContext = context
        if resume { activate() }
    }

    func refresh() async {
        handleAccountChange(currentAccount())
        guard active, accountContext != .unavailable else { return }
        let currentGeneration = generation
        let requestAccount = accountContext
        let id: UUID
        let task: Task<[Contest], Error>
        if let pending = fetchTask, let pendingID = requestID {
            task = pending
            id = pendingID
        } else {
            id = UUID()
            task = Task { try await fetch() }
            fetchTask = task
            requestID = id
            isLoading = contests.isEmpty
        }
        let result = await task.result
        guard active, currentGeneration == generation, requestID == id,
              accountContext == requestAccount, currentAccount() == requestAccount else { return }
        fetchTask = nil
        requestID = nil
        isLoading = false
        now = clock()
        switch result {
        case .success(let rows):
            loadedContests = rows.filter { $0.phase(at: now) != .hidden }
            error = nil
        case .failure(let failure):
            loadedContests = []
            error = failure is ContestError ? failure.localizedDescription : "Impossible de charger les concours. Vérifiez votre connexion."
        }
        updateFeatured()
    }

    private func activate() {
        guard !active else { return }
        active = true
        now = clock()
        guard accountContext != .unavailable else { return }
        pollingTask = Task { [weak self] in
            await self?.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 30_000_000_000) }
                catch { return }
                guard let self, self.active else { return }
                await self.refresh()
            }
        }
    }

    private func deactivate() {
        active = false
        generation += 1
        pollingTask?.cancel()
        pollingTask = nil
        boundaryTask?.cancel()
        boundaryTask = nil
        fetchTask?.cancel()
        fetchTask = nil
        requestID = nil
        loadedContests = []
        loadedFeatured = nil
        isLoading = false
        error = nil
        now = clock()
    }

    private func updateFeatured() {
        boundaryTask?.cancel()
        loadedFeatured = Contest.featured(in: contests, at: now)
        let nextBoundary = contests.flatMap { [$0.startsAt, $0.endsAt] }.filter { $0 > now }.min()
        guard active, let nextBoundary else { boundaryTask = nil; return }
        let delay = min(max(nextBoundary.timeIntervalSince(now), 0.001), 86_400)
        let currentGeneration = generation
        boundaryTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self, self.active, self.generation == currentGeneration else { return }
            self.now = self.clock()
            self.updateFeatured()
        }
    }
}
