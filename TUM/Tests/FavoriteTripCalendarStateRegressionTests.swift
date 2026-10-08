import Foundation

// The runner extracts the real MyTripsViewModel.load method. Only its external
// data source and incidental view-model dependencies are replaced in this test.
private struct FavoriteTrip: Identifiable, Equatable {
    let id: String
    let routeId: String? = "route-A2"
    let directionId: Int? = 0
    let citywayVjourneyId: Int? = nil
    let scheduledDepartureTime: String? = "15:14:00"
    let scheduledArrivalTime: String? = "15:16:00"
    let tripHeadsign: String? = "Collège Aubrac"
}
private struct FavoriteTripDetail { let revision: Int }
private struct FavoriteTripManualStatus {}

@MainActor private final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var currentUser: User? = User(id: "alice")
}

@MainActor private final class SupabaseService {
    static let shared = SupabaseService()
    var result: [FavoriteTrip] = []
    var error: Error?
    var requestUsers: [String] = []
    var holdNextRequest = false
    var pending: CheckedContinuation<[FavoriteTrip], Error>?

    func reset() {
        precondition(pending == nil)
        result = []; error = nil; requestUsers = []; holdNextRequest = false
    }

    func fetchFavoriteTrips(userId: String) async throws -> [FavoriteTrip] {
        requestUsers.append(userId)
        if holdNextRequest {
            holdNextRequest = false
            return try await withCheckedThrowingContinuation { pending = $0 }
        }
        if let error { throw error }
        return result
    }

    func finishWithError(_ error: Error) {
        let continuation = pending
        pending = nil
        continuation!.resume(throwing: error)
    }
}

private extension DateFormatter {
    static let shortDate: DateFormatter = {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = TimeZone(identifier: "Europe/Paris")!
        value.dateFormat = "yyyy-MM-dd"
        return value
    }()
}

@MainActor private final class MyTripsViewModel {
    var favoriteTrips: [FavoriteTrip] = []
    var tripDetails: [String: FavoriteTripDetail] = [:]
    var tripsRunningOnDate: [String: Bool] = [:]
    var isLoading = false
    var isCheckingCalendar = false
    var errorMessage: String?
    var hasLoaded = false
    var loadedUserId: String?
    var detailsDate: String?
    var isLoadingData = false
    var lastFavoritesLoad: Date?
    var lastRealtimeRefresh: Date?
    var calendarRequest = 0
    var calendarCache: [String: (at: Date, values: [String: Bool])] = [:]
    var manualStatusCache: [String: FavoriteTripManualStatus] = [:]
    var detailRequests: [[String]] = []
    var stopTrackingCalls = 0

    func stopTracking() { stopTrackingCalls += 1 }

    func loadDetails(for trips: [FavoriteTrip], date: Date) async -> [String: FavoriteTripDetail] {
        detailRequests.append(trips.map(\.id))
        return Dictionary(uniqueKeysWithValues: trips.map { ($0.id, FavoriteTripDetail(revision: 2)) })
    }

    // EXTRACTED_LOAD
}

@main struct FavoriteTripCalendarStateRegressionTests {
    @MainActor static func main() async {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        let date = ISO8601DateFormatter().date(from: "2026-09-25T12:00:00Z")!
        let dayKey = DateFormatter.shortDate.string(from: date)
        let trip = FavoriteTrip(id: "favorite-a2")
        let service = SupabaseService.shared
        func seeded() -> MyTripsViewModel {
            service.reset()
            AuthStore.shared.currentUser = AuthStore.User(id: "alice")
            let vm = MyTripsViewModel()
            vm.loadedUserId = "alice"
            vm.favoriteTrips = [trip]
            vm.tripDetails = [trip.id: FavoriteTripDetail(revision: 1)]
            vm.tripsRunningOnDate = [trip.id: false]
            vm.calendarCache = [dayKey: (Date(), [trip.id: false])]
            vm.detailsDate = dayKey
            vm.hasLoaded = true
            vm.lastFavoritesLoad = Date()
            service.result = [trip]
            return vm
        }

        for cancellation in [CancellationError() as Error, URLError(.cancelled)] {
            let vm = seeded()
            service.error = cancellation
            await vm.load(for: date, force: true)
            check(vm.errorMessage == nil, "Cancellation must not become a visible refresh error")
            check(vm.favoriteTrips == [trip] && vm.tripDetails[trip.id]?.revision == 1,
                  "Cancellation preserves the cached favorite and its details")
            check(!vm.isLoading && !vm.isLoadingData, "Cancellation releases loading state")
            check(service.requestUsers == ["alice"], "Cancellation is not retried inside load")
        }

        do {
            let vm = seeded()
            service.holdNextRequest = true
            let loading = Task { await vm.load(for: date, force: true) }
            while service.pending == nil { await Task.yield() }
            loading.cancel()
            // Some transports finish with another error after their caller was cancelled.
            service.finishWithError(URLError(.networkConnectionLost))
            await loading.value
            check(vm.errorMessage == nil && vm.favoriteTrips == [trip],
                  "A cancelled task ignores even a late non-cancellation transport error")
            check(!vm.isLoadingData, "Cancelled task leaves subsequent loads possible")
        }

        do {
            let vm = seeded()
            service.holdNextRequest = true
            let loading = Task { await vm.load(for: date, force: true) }
            while service.pending == nil { await Task.yield() }
            AuthStore.shared.currentUser = AuthStore.User(id: "bob")
            service.finishWithError(URLError(.notConnectedToInternet))
            await loading.value
            check(vm.errorMessage == nil, "An old account's late failure is never shown to the new account")
            check(vm.tripsRunningOnDate[trip.id] == false && !vm.calendarCache.isEmpty,
                  "An old account's catch does not mutate calendar state after the account changed")
            check(!vm.isLoadingData, "An old account's request releases its loading lock")
        }

        do {
            let vm = seeded()
            vm.errorMessage = "Earlier refresh failed"
            await vm.load(for: date, force: true)
            check(vm.detailRequests == [[trip.id]], "Force reload fetches details even when the favorite is unchanged")
            check(vm.tripDetails[trip.id]?.revision == 2, "Forced detail refresh replaces the old schedule data")
            check(vm.tripsRunningOnDate.isEmpty && vm.calendarCache.isEmpty,
                  "Forced reload invalidates stale negative calendar answers")
            check(vm.errorMessage == nil && vm.favoriteTrips == [trip], "Successful reload keeps favorites and clears old errors")
        }

        do {
            let vm = seeded()
            service.error = URLError(.notConnectedToInternet)
            await vm.load(for: date, force: true)
            check(vm.favoriteTrips == [trip] && vm.tripDetails[trip.id]?.revision == 1,
                  "A genuine failure keeps saved favorites and last known detail data")
            check(vm.tripsRunningOnDate.isEmpty && vm.calendarCache.isEmpty,
                  "A failed refresh removes negative calendar results that would falsely hide the favorite")
            check(vm.errorMessage?.isEmpty == false, "A genuine failure remains visible without requiring exact copy")
            check(!vm.isLoading && !vm.isLoadingData, "A genuine failure ends loading state")

            let requestCount = service.requestUsers.count
            await vm.load(for: date)
            check(service.requestUsers.count == requestCount && vm.detailRequests.isEmpty,
                  "A fresh cache is reused without another transport or detail request")
            check(vm.errorMessage == nil && vm.favoriteTrips == [trip],
                  "Reentering on a valid cache clears the stale refresh error")
        }

        do {
            service.reset()
            AuthStore.shared.currentUser = AuthStore.User(id: "alice")
            let vm = MyTripsViewModel()
            service.error = URLError(.notConnectedToInternet)
            await vm.load(for: date)
            check(vm.favoriteTrips.isEmpty && vm.errorMessage?.isEmpty == false,
                  "Initial real failure remains an error rather than inventing saved favorites")
            check(!vm.isLoadingData && !vm.isLoading, "Initial failure clears the loading indicator")
        }

        print("FavoriteTripCalendarStateRegressionTests: \(checks) checks passed")
    }
}
