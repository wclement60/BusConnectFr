import SwiftUI

// Only account/network data is stubbed; Binding, NavigationPath and routing bodies
// come from SwiftUI and HomeView.swift. This does not simulate UIKit animations.
private struct BusNetwork: Hashable {
    let networkId: String
}

private struct PendingNetworkBanner {
    let networkId: String
}

private enum SupabaseService {
    static func networkIdsMatch(_ lhs: String, _ rhs: String) -> Bool { lhs == rhs }
}

@MainActor
private enum HomeOnboardingStore {
    static var shouldShow = false
}

@MainActor
private final class HomeViewModel {
    var defaultNetwork: BusNetwork? = BusNetwork(networkId: "default")
    var networksByRegion: [(region: String, networks: [BusNetwork])] = [
        ("Region", [BusNetwork(networkId: "default"), BusNetwork(networkId: "chosen")])
    ]
}

@MainActor
private final class NotificationRouter {
    var pendingRoute: String?
    var pendingNetworkBanner: PendingNetworkBanner?
    var pendingWidgetStop: String?
}

// State-like reference storage lets the extracted nonmutating View methods run
// without mounting a view; SwiftUI's navigation value types remain unchanged.
@propertyWrapper
private struct HarnessState<Value> {
    private final class Storage {
        var value: Value
        init(_ value: Value) { self.value = value }
    }
    private let storage: Storage
    init(wrappedValue: Value) { storage = Storage(wrappedValue) }
    var wrappedValue: Value {
        get { storage.value }
        nonmutating set { storage.value = newValue }
    }
}

@MainActor
private struct HomeNavigationHarness {
    let vm = HomeViewModel()
    let router = NotificationRouter()
    @HarnessState var navigationPath = NavigationPath()
    @HarnessState var hasHandledInitialNavigation = false
    @HarnessState var showAuth = false
    @HarnessState var showRegister = false
    @HarnessState var isHomeSearchActive = false
    @HarnessState var showConnectPlusPaywall = false
    @HarnessState var showConnectPlusSupporters = false
    @HarnessState var showAdmin = false
    @HarnessState var showHomeOnboarding = false
    @HarnessState var showWhatsNew = false
    @HarnessState var showInteractivePlan = false
    @HarnessState var showItinerary = false
    @HarnessState var showTrainSchedules = false
    @HarnessState var showRouteFromNotif = false
    @HarnessState var showNetworkBannerFromNotif = false
    @HarnessState var showWidgetStop = false
    @HarnessState var activeRoute: String? = nil
    @HarnessState var activeWidgetStop: String? = nil
    @HarnessState var activeNetworkBannerNotif: PendingNetworkBanner? = nil
    @HarnessState var presentedBannerNetwork: BusNetwork? = nil

    // EXTRACTED_HOME_NAVIGATION
}

@main
private struct HomeNavigationRegressionTests {
    @MainActor
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        func path(_ networkId: String) -> NavigationPath {
            var result = NavigationPath()
            result.append(BusNetwork(networkId: networkId))
            return result
        }

        let initial = HomeNavigationHarness()
        initial.redirectToDefaultIfNeeded()
        check(initial.navigationPath == path("default"), "Initial load pushes the default network")
        check(initial.hasHandledInitialNavigation, "Initial routing is consumed after the push")
        for _ in 0..<5 { initial.redirectToDefaultIfNeeded() }
        check(initial.navigationPath.count == 1, "Concurrent load/appearance triggers cannot duplicate the default push")
        initial.homeNavigationPath.wrappedValue = NavigationPath()
        for _ in 0..<5 { initial.redirectToDefaultIfNeeded() }
        check(initial.navigationPath.isEmpty, "Native Back stays at Home on every later appearance")

        let manual = HomeNavigationHarness()
        manual.vm.defaultNetwork = nil
        manual.redirectToDefaultIfNeeded()
        manual.homeNavigationPath.wrappedValue = path("chosen")
        check(manual.hasHandledInitialNavigation, "Choosing a network before account loading completes owns navigation")
        manual.vm.defaultNetwork = BusNetwork(networkId: "default")
        manual.redirectToDefaultIfNeeded()
        check(manual.navigationPath == path("chosen"), "A late default-network response cannot replace the user's chosen network")
        manual.homeNavigationPath.wrappedValue = NavigationPath()
        for _ in 0..<5 { manual.redirectToDefaultIfNeeded() }
        check(manual.navigationPath.isEmpty, "Native Back from a manual network cannot bounce into the default network")

        let cancelledSwipe = HomeNavigationHarness()
        cancelledSwipe.homeNavigationPath.wrappedValue = path("chosen")
        let retainedPath = cancelledSwipe.homeNavigationPath.wrappedValue
        cancelledSwipe.redirectToDefaultIfNeeded()
        cancelledSwipe.homeNavigationPath.wrappedValue = retainedPath
        check(cancelledSwipe.navigationPath == path("chosen"), "An interactive Back that retains its path leaves the chosen network intact")
        cancelledSwipe.homeNavigationPath.wrappedValue = NavigationPath()
        cancelledSwipe.redirectToDefaultIfNeeded()
        check(cancelledSwipe.navigationPath.isEmpty, "A later completed Back still cannot restart automatic routing")

        let delayedDefault = HomeNavigationHarness()
        delayedDefault.vm.defaultNetwork = nil
        delayedDefault.homeNavigationPath.wrappedValue = NavigationPath()
        delayedDefault.redirectToDefaultIfNeeded()
        check(!delayedDefault.hasHandledInitialNavigation, "An empty initial binding or unfinished account load does not consume routing")
        delayedDefault.vm.defaultNetwork = BusNetwork(networkId: "default")
        delayedDefault.redirectToDefaultIfNeeded()
        check(delayedDefault.navigationPath == path("default"), "The first available default can still open after account loading")

        let presentationGates: [(String, WritableKeyPath<HomeNavigationHarness, Bool>)] = [
            ("auth", \.showAuth), ("registration", \.showRegister),
            ("search", \.isHomeSearchActive), ("paywall", \.showConnectPlusPaywall),
            ("supporters", \.showConnectPlusSupporters), ("admin", \.showAdmin),
            ("onboarding", \.showHomeOnboarding), ("what's new", \.showWhatsNew),
            ("map", \.showInteractivePlan), ("itinerary", \.showItinerary),
            ("train schedules", \.showTrainSchedules), ("notification route", \.showRouteFromNotif),
            ("notification banner", \.showNetworkBannerFromNotif), ("widget stop", \.showWidgetStop)
        ]
        for (name, keyPath) in presentationGates {
            var home = HomeNavigationHarness()
            home[keyPath: keyPath] = true
            home.redirectToDefaultIfNeeded()
            check(home.navigationPath.isEmpty && !home.hasHandledInitialNavigation, "The \(name) presentation blocks automatic routing")
            home[keyPath: keyPath] = false
            home.redirectToDefaultIfNeeded()
            check(home.navigationPath == path("default"), "Deferred initial routing is available after the \(name) gate clears")
        }

        let onboarding = HomeNavigationHarness()
        HomeOnboardingStore.shouldShow = true
        onboarding.redirectToDefaultIfNeeded()
        check(onboarding.navigationPath.isEmpty, "Required onboarding blocks routing before its cover is presented")
        HomeOnboardingStore.shouldShow = false
        onboarding.redirectToDefaultIfNeeded()
        check(onboarding.navigationPath == path("default"), "The dismissal continuation can perform initial routing once onboarding finishes")

        let route = HomeNavigationHarness()
        route.router.pendingRoute = "route-link"
        route.redirectToDefaultIfNeeded()
        check(route.navigationPath.isEmpty, "A pending notification route takes priority over the default")
        route.presentRouteFromNotificationIfNeeded()
        check(route.activeRoute == "route-link" && route.showRouteFromNotif && route.router.pendingRoute == nil, "The production presenter consumes the pending route")
        route.showRouteFromNotif = false
        route.redirectToDefaultIfNeeded()
        check(route.navigationPath.isEmpty && route.hasHandledInitialNavigation, "Returning from an external route does not open the default")

        let widget = HomeNavigationHarness()
        widget.router.pendingWidgetStop = "widget-stop"
        widget.redirectToDefaultIfNeeded()
        check(widget.navigationPath.isEmpty, "A pending widget stop takes priority over the default")
        widget.presentWidgetStopIfNeeded()
        check(widget.activeWidgetStop == "widget-stop" && widget.showWidgetStop && widget.router.pendingWidgetStop == nil, "The production presenter consumes the pending widget stop")
        widget.showWidgetStop = false
        widget.redirectToDefaultIfNeeded()
        check(widget.navigationPath.isEmpty && widget.hasHandledInitialNavigation, "Returning from a widget stop does not open the default")

        let banner = HomeNavigationHarness()
        banner.router.pendingNetworkBanner = PendingNetworkBanner(networkId: "chosen")
        banner.redirectToDefaultIfNeeded()
        check(banner.navigationPath.isEmpty, "A pending network banner takes priority over the default")
        banner.presentNetworkBannerFromNotificationIfNeeded()
        check(banner.presentedBannerNetwork?.networkId == "chosen" && banner.showNetworkBannerFromNotif && banner.router.pendingNetworkBanner == nil, "The production presenter opens the banner's network")
        banner.showNetworkBannerFromNotif = false
        banner.redirectToDefaultIfNeeded()
        check(banner.navigationPath.isEmpty && banner.hasHandledInitialNavigation, "Returning from a network banner does not open the default")

        print("HomeNavigationRegressionTests: \(checks) checks passed")
    }
}
