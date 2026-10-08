import Foundation
import CoreLocation
import Combine
import UIKit
import UserNotifications
import ActivityKit

/// Position GPS admin qui remplace GTFS-RT / SIRI / Cityway Server R pour une course.
struct AdminTripLiveGpsFix: Equatable {
    let networkId: String
    let tripId: String
    let routeId: String
    let directionId: Int?
    let citywayTripId: Int?
    let serviceDate: String
    let latitude: Double
    let longitude: Double
    let bearing: Double?
    let speed: Double?
    let accuracy: Double?
    let adminUserId: String
    let isActive: Bool
    let updatedAt: Date

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var isFresh: Bool {
        Date().timeIntervalSince(updatedAt) < 25
    }

    var ageSeconds: Int {
        max(0, Int(Date().timeIntervalSince(updatedAt)))
    }

    func asVehiclePosition(
        fallbackVehicleId: String?,
        tripId: String,
        directionId: Int?
    ) -> ActiveVehiclePosition {
        let stableId: String = {
            if let fallbackVehicleId, !fallbackVehicleId.isEmpty,
               !fallbackVehicleId.hasPrefix("trip-"),
               !fallbackVehicleId.hasPrefix("coord-") {
                return fallbackVehicleId
            }
            return "\(AdminTripLiveGpsStore.vehicleIdPrefix)\(networkId)-\(tripId)"
        }()
        return ActiveVehiclePosition(
            vehicleId: stableId,
            vehicleLabel: nil,
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            directionId: directionId ?? self.directionId,
            stopId: nil,
            stopSequence: nil,
            currentStatus: "IN_TRANSIT_TO",
            latitude: latitude,
            longitude: longitude,
            lat: nil,
            lon: nil,
            bearing: bearing,
            speed: speed,
            timestamp: String(Int(Date().timeIntervalSince1970)),
            isApproximate: false
        )
    }

    func matches(
        networkId: String,
        tripId: String?,
        citywayTripId: Int?,
        gtfsTripId: String?
    ) -> Bool {
        guard isActive else { return false }
        guard SupabaseService.normalizedNetworkId(self.networkId)
                == SupabaseService.normalizedNetworkId(networkId) else {
            return false
        }
        return Self.sameTrip(
            citywayTripId: citywayTripId,
            gtfsTripId: gtfsTripId ?? tripId,
            sessionCitywayTripId: self.citywayTripId,
            sessionTripId: self.tripId
        )
    }

    static func sameTrip(
        citywayTripId: Int?,
        gtfsTripId: String?,
        sessionCitywayTripId: Int?,
        sessionTripId: String
    ) -> Bool {
        if let citywayTripId, let sessionCitywayTripId {
            return citywayTripId == sessionCitywayTripId
        }
        if let citywayTripId {
            return sessionTripId == String(citywayTripId)
        }
        let gtfs = gtfsTripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !gtfs.isEmpty else { return false }
        return sessionTripId == gtfs
    }
}

struct AdminTripLiveGpsSession: Equatable {
    let networkId: String
    let tripId: String
    let routeId: String
    let directionId: Int
    let citywayTripId: Int?
    let serviceDate: String
    let caption: String?
    let lineNumber: String?
    let originName: String?
    let destinationName: String?
    let lineColorHex: String?
    let lineTextColorHex: String?

    var liveActivityState: AdminTripLiveGpsAttributes.ContentState {
        AdminTripLiveGpsAttributes.ContentState(
            lineNumber: cleaned(lineNumber) ?? cleaned(routeId) ?? "",
            originName: cleaned(originName) ?? "",
            destinationName: cleaned(destinationName) ?? cleaned(caption) ?? "",
            isLive: true,
            lineColorHex: cleaned(lineColorHex) ?? "",
            lineTextColorHex: cleaned(lineTextColorHex) ?? ""
        )
    }

    var notificationBody: String {
        let state = liveActivityState
        var parts: [String] = []
        if !state.lineNumber.isEmpty { parts.append("Ligne \(state.lineNumber)") }
        if !state.originName.isEmpty || !state.destinationName.isEmpty {
            parts.append("\(state.originName.isEmpty ? "—" : state.originName) → \(state.destinationName.isEmpty ? "—" : state.destinationName)")
        }
        if parts.isEmpty, let caption, !caption.isEmpty { parts.append(caption) }
        parts.append("Le GPS de ce téléphone met à jour ce trajet en direct.")
        return parts.joined(separator: "\n")
    }

    private func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct AdminTripLiveGpsRow: Decodable {
    let networkId: String
    let tripId: String
    let routeId: String
    let directionId: Int?
    let citywayTripId: Int?
    let serviceDate: String
    let latitude: Double
    let longitude: Double
    let bearing: Double?
    let speed: Double?
    let accuracy: Double?
    let adminUserId: String
    let isActive: Bool
    let updatedAt: Date

    func asFix() -> AdminTripLiveGpsFix {
        AdminTripLiveGpsFix(
            networkId: networkId,
            tripId: tripId,
            routeId: routeId,
            directionId: directionId,
            citywayTripId: citywayTripId,
            serviceDate: serviceDate,
            latitude: latitude,
            longitude: longitude,
            bearing: bearing,
            speed: speed,
            accuracy: accuracy,
            adminUserId: adminUserId,
            isActive: isActive,
            updatedAt: updatedAt
        )
    }
}

private struct AdminTripLiveGpsUpsert: Encodable {
    let network_id: String
    let trip_id: String
    let route_id: String
    let direction_id: Int
    let cityway_trip_id: Int?
    let service_date: String
    let latitude: Double
    let longitude: Double
    let bearing: Double?
    let speed: Double?
    let accuracy: Double?
    let admin_user_id: String
    let is_active: Bool
    let updated_at: String
}

private struct AdminTripLiveGpsConnectUpsert: Encodable {
    let network_id: String
    let trip_id: String
    let route_id: String
    let direction_id: Int
    let cityway_trip_id: Int?
    let service_date: String
    let latitude: Double
    let longitude: Double
    let bearing: Double?
    let speed: Double?
    let accuracy: Double?
    let admin_user_id: String
    let is_active: Bool
    let updated_at: String
    let revoked_at: String?
    let revoked_by: String?

    enum CodingKeys: String, CodingKey {
        case network_id
        case trip_id
        case route_id
        case direction_id
        case cityway_trip_id
        case service_date
        case latitude
        case longitude
        case bearing
        case speed
        case accuracy
        case admin_user_id
        case is_active
        case updated_at
        case revoked_at
        case revoked_by
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(network_id, forKey: .network_id)
        try container.encode(trip_id, forKey: .trip_id)
        try container.encode(route_id, forKey: .route_id)
        try container.encode(direction_id, forKey: .direction_id)
        try container.encodeIfPresent(cityway_trip_id, forKey: .cityway_trip_id)
        try container.encode(service_date, forKey: .service_date)
        try container.encode(latitude, forKey: .latitude)
        try container.encode(longitude, forKey: .longitude)
        try container.encodeIfPresent(bearing, forKey: .bearing)
        try container.encodeIfPresent(speed, forKey: .speed)
        try container.encodeIfPresent(accuracy, forKey: .accuracy)
        try container.encode(admin_user_id, forKey: .admin_user_id)
        try container.encode(is_active, forKey: .is_active)
        try container.encode(updated_at, forKey: .updated_at)
        try container.encodeNil(forKey: .revoked_at)
        try container.encodeNil(forKey: .revoked_by)
    }
}

private struct AdminTripLiveGpsRevokeRow: Decodable {
    let isActive: Bool
    let revokedAt: String?
}

enum AdminTripLiveGpsError: LocalizedError {
    case notSignedIn
    case locationDenied
    case locationUnavailable
    case publishFailed(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Connectez-vous pour piloter la position de ce trajet."
        case .locationDenied:
            return "Autorisez la localisation pour remplacer le GPS du bus par celui de ce téléphone."
        case .locationUnavailable:
            return "Position GPS indisponible. Sortez à l’extérieur ou réessayez."
        case .publishFailed(let message):
            return message
        }
    }
}

/// Publie le GPS admin et le redistribue à tous les téléphones qui regardent la course.
@MainActor
final class AdminTripLiveGpsStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = AdminTripLiveGpsStore()
    static let vehicleIdPrefix = "admin-gps-"
    static let tableName = "admin_trip_live_gps"
    nonisolated static let notificationId = "admin-trip-live-gps"
    nonisolated static let notificationCategoryId = "ADMIN_TRIP_LIVE_GPS"
    nonisolated static let disconnectActionId = "ADMIN_GPS_DISCONNECT"

    @Published private(set) var session: AdminTripLiveGpsSession?
    @Published private(set) var localFix: AdminTripLiveGpsFix?
    @Published private(set) var remoteFixes: [AdminTripLiveGpsFix] = []
    @Published private(set) var revision = 0
    @Published private(set) var isPublishing = false
    @Published var lastError: String?

    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<CLAuthorizationStatus, Never>] = []
    private var watchedNetworkId = ""
    private var watchedRouteId = ""
    private var realtimeClient: SupabaseRealtimeClient?
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var lastPublishedAt: Date?
    private var lastPublishedCoordinate: CLLocationCoordinate2D?
    private var lastPublishedBearing: Double?
    private var lastGoodBearing: Double?
    private var lastHeading: Double?
    private var lastFixCoordinate: CLLocationCoordinate2D?
    private var pausedByBackground = false
    private var lastNotificationEnsureAt: Date?
    private var liveActivity: Activity<AdminTripLiveGpsAttributes>?
    private var becomeActiveObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?
    private var nextStopName = ""
    private var minutesToTerminus = 0
    private var tripProgress = 0.0
    private var passedStops = 0
    private var totalStops = 0
    private var lastLiveActivityPushAt: Date?
    private var publishGeneration = 0
    /// Ignore les events realtime / revoke antérieurs à cette connexion.
    private var sessionStartedAt = Date.distantPast

    var isBroadcasting: Bool { session != nil }

    override private init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.headingFilter = 8
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        AdminTripLiveGpsControl.startDarwinObserverIfNeeded()
        observeLifecycle()
    }

    static func isOverrideVehicle(_ vehicle: ActiveVehiclePosition) -> Bool {
        if let id = vehicle.vehicleId, id.hasPrefix(vehicleIdPrefix) { return true }
        return vehicle.id.hasPrefix(vehicleIdPrefix)
    }

    func isBroadcasting(
        networkId: String,
        tripId: String?,
        citywayTripId: Int?
    ) -> Bool {
        guard let session else { return false }
        guard SupabaseService.normalizedNetworkId(session.networkId)
                == SupabaseService.normalizedNetworkId(networkId) else {
            return false
        }
        return AdminTripLiveGpsFix.sameTrip(
            citywayTripId: citywayTripId,
            gtfsTripId: tripId,
            sessionCitywayTripId: session.citywayTripId,
            sessionTripId: session.tripId
        )
    }

    func isBroadcasting(networkId: String, routeId: String) -> Bool {
        guard let session else { return false }
        guard SupabaseService.normalizedNetworkId(session.networkId)
                == SupabaseService.normalizedNetworkId(networkId) else {
            return false
        }
        return SupabaseService.routeIdsMatch(session.routeId, routeId)
    }

    func updateLiveActivityProgress(
        nextStopName: String,
        minutesToTerminus: Int,
        progress: Double,
        passedStops: Int,
        totalStops: Int
    ) {
        guard session != nil else { return }
        self.nextStopName = nextStopName
        self.minutesToTerminus = max(0, minutesToTerminus)
        self.tripProgress = min(max(progress, 0), 1)
        self.passedStops = max(0, passedStops)
        self.totalStops = max(0, totalStops)
        Task { await pushLiveActivityState(force: false) }
    }

    func fix(
        networkId: String,
        tripId: String?,
        citywayTripId: Int?,
        gtfsTripId: String?
    ) -> AdminTripLiveGpsFix? {
        if let localFix,
           isBroadcasting(networkId: networkId, tripId: tripId, citywayTripId: citywayTripId) {
            return localFix
        }
        return remoteFixes.first {
            $0.matches(
                networkId: networkId,
                tripId: tripId,
                citywayTripId: citywayTripId,
                gtfsTripId: gtfsTripId
            )
        }
    }

    /// GPS admin de la ligne, même si un autre trajet / une autre direction est affiché.
    func fixOnRoute(networkId: String, routeId: String) -> AdminTripLiveGpsFix? {
        if let localFix, isBroadcasting(networkId: networkId, routeId: routeId) {
            return localFix
        }
        return remoteFixes.first {
            $0.isActive
                && SupabaseService.normalizedNetworkId($0.networkId)
                    == SupabaseService.normalizedNetworkId(networkId)
                && SupabaseService.routeIdsMatch($0.routeId, routeId)
        }
    }

    func startWatching(networkId: String, routeId: String) {
        if watchedNetworkId != networkId || watchedRouteId != routeId {
            remoteFixes = []
        }
        watchedNetworkId = networkId
        watchedRouteId = routeId
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.reloadRemote()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.reloadRemote()
            }
        }
        startRealtime()
    }

    func stopWatching() {
        pollTask?.cancel()
        pollTask = nil
        realtimeClient?.disconnect()
        realtimeClient = nil
        watchedNetworkId = ""
        watchedRouteId = ""
        remoteFixes = []
        bump()
    }

    func connect(
        networkId: String,
        tripId: String,
        routeId: String,
        directionId: Int,
        citywayTripId: Int?,
        serviceDate: Date,
        caption: String? = nil,
        lineNumber: String? = nil,
        originName: String? = nil,
        destinationName: String? = nil,
        lineColorHex: String? = nil,
        lineTextColorHex: String? = nil
    ) async throws {
        guard let userId = AuthStore.shared.currentUser?.id else {
            throw AdminTripLiveGpsError.notSignedIn
        }
        try await ensureLocationAuthorized()
        if isBroadcasting(networkId: networkId, tripId: tripId, citywayTripId: citywayTripId) {
            if let location = manager.location {
                applyLocalLocation(location, userId: userId)
                try await publish(location, userId: userId, force: true, clearRevoke: true)
            }
            bump()
            return
        }
        if session != nil {
            await disconnect(publish: true)
        }
        publishGeneration += 1
        let isoDate = DateFormatter.shortDate.string(from: serviceDate)
        session = AdminTripLiveGpsSession(
            networkId: networkId,
            tripId: tripId,
            routeId: routeId,
            directionId: directionId,
            citywayTripId: citywayTripId,
            serviceDate: isoDate,
            caption: caption?.trimmingCharacters(in: .whitespacesAndNewlines),
            lineNumber: lineNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
            originName: originName?.trimmingCharacters(in: .whitespacesAndNewlines),
            destinationName: destinationName?.trimmingCharacters(in: .whitespacesAndNewlines),
            lineColorHex: lineColorHex?.trimmingCharacters(in: .whitespacesAndNewlines),
            lineTextColorHex: lineTextColorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        sessionStartedAt = Date()
        lastError = nil
        isPublishing = true
        pausedByBackground = false
        lastPublishedAt = nil
        lastPublishedCoordinate = nil
        lastPublishedBearing = nil
        lastGoodBearing = nil
        lastHeading = nil
        lastFixCoordinate = nil
        AdminTripLiveGpsControl.clearDisconnectRequest()
        // Lever le revoke AVANT tout upsert GPS : sinon le trigger
        // force is_active=false et la reco du même trajet échoue.
        try await resumeAfterRemoteRevoke()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
        startHeartbeat()
        await startLiveSessionPresentation()
        if let location = manager.location {
            applyLocalLocation(location, userId: userId)
            try await publish(location, userId: userId, force: true, clearRevoke: true)
        }
        bump()
    }

    func disconnect() async {
        await disconnect(publish: true)
    }

    // MARK: - Location

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let waiters = authorizationWaiters
        authorizationWaiters.removeAll()
        waiters.forEach { $0.resume(returning: status) }
        if session != nil, status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        guard let userId = AuthStore.shared.currentUser?.id, session != nil else { return }
        if AdminTripLiveGpsControl.consumeDisconnectRequest() {
            Task { await disconnect() }
            return
        }
        applyLocalLocation(location, userId: userId)
        Task { try? await publish(location, userId: userId, force: false) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        guard heading >= 0 else { return }
        lastHeading = heading
        lastGoodBearing = heading
        guard let userId = AuthStore.shared.currentUser?.id, session != nil else { return }
        if let location = manager.location {
            applyLocalLocation(location, userId: userId)
            Task { try? await publish(location, userId: userId, force: false) }
        } else if let fix = localFix {
            lastGoodBearing = heading
            localFix = AdminTripLiveGpsFix(
                networkId: fix.networkId,
                tripId: fix.tripId,
                routeId: fix.routeId,
                directionId: fix.directionId,
                citywayTripId: fix.citywayTripId,
                serviceDate: fix.serviceDate,
                latitude: fix.latitude,
                longitude: fix.longitude,
                bearing: heading,
                speed: fix.speed,
                accuracy: fix.accuracy,
                adminUserId: fix.adminUserId,
                isActive: true,
                updatedAt: Date()
            )
            bump()
            let location = CLLocation(
                coordinate: fix.coordinate,
                altitude: 0,
                horizontalAccuracy: fix.accuracy ?? 10,
                verticalAccuracy: -1,
                course: heading,
                speed: fix.speed ?? -1,
                timestamp: Date()
            )
            Task { try? await publish(location, userId: userId, force: false) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        #if DEBUG
        print("AdminTripLiveGps: \(error.localizedDescription)")
        #endif
        if session != nil, localFix == nil {
            lastError = AdminTripLiveGpsError.locationUnavailable.localizedDescription
        }
    }

    // MARK: - Private

    private func ensureLocationAuthorized() async throws {
        let status = manager.authorizationStatus
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            return
        case .notDetermined:
            let next = await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                manager.requestWhenInUseAuthorization()
            }
            guard next == .authorizedAlways || next == .authorizedWhenInUse else {
                throw AdminTripLiveGpsError.locationDenied
            }
        default:
            throw AdminTripLiveGpsError.locationDenied
        }
    }

    private func applyLocalLocation(_ location: CLLocation, userId: String) {
        guard let session else { return }
        let course = resolvedBearing(from: location)
        let speed = location.speed >= 0 ? location.speed : nil
        localFix = AdminTripLiveGpsFix(
            networkId: session.networkId,
            tripId: session.tripId,
            routeId: session.routeId,
            directionId: session.directionId,
            citywayTripId: session.citywayTripId,
            serviceDate: session.serviceDate,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            bearing: course,
            speed: speed,
            accuracy: location.horizontalAccuracy > 0 ? location.horizontalAccuracy : nil,
            adminUserId: userId,
            isActive: true,
            updatedAt: Date()
        )
        lastFixCoordinate = location.coordinate
        bump()
    }

    private func resolvedBearing(from location: CLLocation) -> Double? {
        // À l'arrêt iOS envoie souvent course=0 (nord) avec une accuracy ≥ 0.
        // On ne croit le course GPS que si on avance vraiment.
        let moving = location.speed > 0.7
        let courseReliable = location.course >= 0
            && location.courseAccuracy >= 0
            && location.courseAccuracy < 40
            && moving
        if courseReliable {
            lastGoodBearing = location.course
            lastFixCoordinate = location.coordinate
            return location.course
        }
        if let heading = lastHeading {
            lastGoodBearing = heading
            lastFixCoordinate = location.coordinate
            return heading
        }
        if let previous = lastFixCoordinate {
            let from = CLLocation(latitude: previous.latitude, longitude: previous.longitude)
            let moved = from.distance(from: location)
            if moved >= 8 {
                let bearing = Self.bearing(from: previous, to: location.coordinate)
                lastGoodBearing = bearing
                lastFixCoordinate = location.coordinate
                return bearing
            }
        }
        lastFixCoordinate = location.coordinate
        return lastGoodBearing
    }

    private static func bearing(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let lat1 = from.latitude * .pi / 180
        let lat2 = to.latitude * .pi / 180
        let dLon = (to.longitude - from.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    private func publish(
        _ location: CLLocation,
        userId: String,
        force: Bool,
        clearRevoke: Bool = false
    ) async throws {
        guard let session else { return }
        let generation = publishGeneration
        if !clearRevoke, await isRemoteRevoked() {
            lastError = "Un administrateur a coupé la position instantanée."
            await disconnect(publish: false)
            return
        }
        guard generation == publishGeneration, self.session?.tripId == session.tripId else { return }
        let now = Date()
        let bearing = resolvedBearing(from: location) ?? lastGoodBearing
        if !force, let lastPublishedAt, now.timeIntervalSince(lastPublishedAt) < 0.9 {
            return
        }
        if !force, let previous = lastPublishedCoordinate {
            let moved = CLLocation(latitude: previous.latitude, longitude: previous.longitude)
                .distance(from: location)
            let bearingDelta = abs((bearing ?? -1) - (lastPublishedBearing ?? -1))
            let bearingChanged = bearingDelta >= 8 && bearingDelta <= 352
            if moved < 2, !bearingChanged, now.timeIntervalSince(lastPublishedAt ?? .distantPast) < 3 {
                return
            }
        }
        guard generation == publishGeneration, self.session?.tripId == session.tripId else { return }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: now)
        let data: Data
        if clearRevoke {
            data = try JSONEncoder().encode(
                AdminTripLiveGpsConnectUpsert(
                    network_id: session.networkId,
                    trip_id: session.tripId,
                    route_id: session.routeId,
                    direction_id: session.directionId,
                    cityway_trip_id: session.citywayTripId,
                    service_date: session.serviceDate,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    bearing: bearing,
                    speed: location.speed >= 0 ? location.speed : nil,
                    accuracy: location.horizontalAccuracy > 0 ? location.horizontalAccuracy : nil,
                    admin_user_id: userId,
                    is_active: true,
                    updated_at: stamp,
                    revoked_at: nil,
                    revoked_by: nil
                )
            )
        } else {
            data = try JSONEncoder().encode(
                AdminTripLiveGpsUpsert(
                    network_id: session.networkId,
                    trip_id: session.tripId,
                    route_id: session.routeId,
                    direction_id: session.directionId,
                    cityway_trip_id: session.citywayTripId,
                    service_date: session.serviceDate,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    bearing: bearing,
                    speed: location.speed >= 0 ? location.speed : nil,
                    accuracy: location.horizontalAccuracy > 0 ? location.horizontalAccuracy : nil,
                    admin_user_id: userId,
                    is_active: true,
                    updated_at: stamp
                )
            )
        }
        guard generation == publishGeneration, self.session?.tripId == session.tripId else { return }
        do {
            try await SupabaseService.shared.upsert(
                into: Self.tableName,
                values: data,
                onConflict: "network_id,trip_id,service_date"
            )
            guard generation == publishGeneration, self.session?.tripId == session.tripId else { return }
            lastPublishedAt = now
            lastPublishedCoordinate = location.coordinate
            lastPublishedBearing = bearing
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            throw AdminTripLiveGpsError.publishFailed(error.localizedDescription)
        }
    }

    private func disconnect(publish: Bool) async {
        let previous = session
        publishGeneration += 1
        session = nil
        isPublishing = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        manager.stopUpdatingHeading()
        manager.stopUpdatingLocation()
        localFix = nil
        lastPublishedAt = nil
        lastPublishedCoordinate = nil
        lastPublishedBearing = nil
        lastGoodBearing = nil
        lastHeading = nil
        lastFixCoordinate = nil
        nextStopName = ""
        minutesToTerminus = 0
        tripProgress = 0
        passedStops = 0
        totalStops = 0
        lastLiveActivityPushAt = nil
        unpinPersistentNotification()
        liveActivity = nil
        await AdminTripLiveGpsControl.endAllLiveActivities()
        if let previous {
            remoteFixes.removeAll {
                SupabaseService.normalizedNetworkId($0.networkId)
                    == SupabaseService.normalizedNetworkId(previous.networkId)
                    && (
                        $0.tripId == previous.tripId
                            || $0.citywayTripId == previous.citywayTripId
                    )
            }
        }
        bump()
        guard publish, let previous, let userId = AuthStore.shared.currentUser?.id else { return }
        struct Deactivate: Encodable {
            let is_active: Bool
            let revoked_at: String
            let revoked_by: String
            let admin_user_id: String
            let updated_at: String
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: Date())
        try? await SupabaseService.shared.update(
            from: Self.tableName,
            query: [
                "network_id": "eq.\(previous.networkId)",
                "trip_id": "eq.\(previous.tripId)",
                "service_date": "eq.\(previous.serviceDate)",
            ],
            values: Deactivate(
                is_active: false,
                revoked_at: stamp,
                revoked_by: userId,
                admin_user_id: userId,
                updated_at: stamp
            )
        )
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self, self.session != nil else { return }
                if AdminTripLiveGpsControl.consumeDisconnectRequest() {
                    await self.disconnect()
                    return
                }
                tick &+= 1
                if tick % 4 != 0 { continue }
                if await self.isRemoteRevoked() {
                    self.lastError = "Un administrateur a coupé la position instantanée."
                    await self.disconnect(publish: false)
                    return
                }
                guard let userId = AuthStore.shared.currentUser?.id else { continue }
                let location = self.manager.location
                    ?? self.localFix.map {
                        CLLocation(
                            coordinate: $0.coordinate,
                            altitude: 0,
                            horizontalAccuracy: $0.accuracy ?? 10,
                            verticalAccuracy: -1,
                            course: $0.bearing ?? -1,
                            speed: $0.speed ?? -1,
                            timestamp: Date()
                        )
                    }
                guard let location else { continue }
                self.applyLocalLocation(location, userId: userId)
                try? await self.publish(location, userId: userId, force: false)
                await self.pushLiveActivityState(force: false)
                self.ensurePersistentNotification()
            }
        }
    }

    private func reloadRemote() async {
        let networkId = watchedNetworkId
        let routeId = watchedRouteId
        guard !networkId.isEmpty, !routeId.isEmpty else { return }
        let rows: [AdminTripLiveGpsRow] = (try? await SupabaseService.shared.fetch(
            from: Self.tableName,
            query: [
                "network_id": "eq.\(networkId)",
                "route_id": "eq.\(routeId)",
                "is_active": "eq.true",
            ],
            select: "network_id,trip_id,route_id,direction_id,cityway_trip_id,service_date,latitude,longitude,bearing,speed,accuracy,admin_user_id,is_active,updated_at"
        )) ?? []
        guard !Task.isCancelled else { return }
        let today = DateFormatter.shortDate.string(from: Date())
        remoteFixes = rows.compactMap { row in
            let fix = row.asFix()
            guard fix.serviceDate == today || fix.serviceDate.isEmpty else { return nil }
            guard fix.isFresh else { return nil }
            return fix
        }
        bump()
    }

    private func startRealtime() {
        realtimeClient?.disconnect()
        let client = SupabaseRealtimeClient(
            table: Self.tableName,
            events: ["*"]
        ) { [weak self] change in
            Task { @MainActor [weak self] in
                self?.applyRealtime(change)
            }
        }
        realtimeClient = client
        client.connect()
    }

    private func applyRealtime(_ change: SupabaseRealtimeClient.ChangeEvent) {
        let record = change.record
        if shouldKickLocalSession(record) {
            lastError = "Un administrateur a coupé la position instantanée."
            Task { await disconnect(publish: false) }
            return
        }
        let network = stringValue(record["network_id"]) ?? ""
        let route = stringValue(record["route_id"]) ?? ""
        guard !watchedNetworkId.isEmpty else { return }
        if !network.isEmpty,
           SupabaseService.normalizedNetworkId(network)
            != SupabaseService.normalizedNetworkId(watchedNetworkId) {
            return
        }
        if !route.isEmpty, !SupabaseService.routeIdsMatch(route, watchedRouteId) {
            return
        }
        switch change.kind {
        case .insert, .update:
            if let fix = fix(fromRealtime: record) {
                upsertRemote(fix)
            } else {
                Task { await reloadRemote() }
            }
        case .delete:
            if let tripId = stringValue(record["trip_id"]) {
                remoteFixes.removeAll {
                    SupabaseService.tripIdsMatch($0.tripId, tripId)
                        && $0.networkId == watchedNetworkId
                }
                bump()
            }
        }
    }

    private func shouldKickLocalSession(_ record: [String: Any]) -> Bool {
        guard session != nil else { return false }
        // La reco envoie encore l’écho realtime du revoke précédent.
        if Date().timeIntervalSince(sessionStartedAt) < 4 { return false }
        guard stringValue(record["revoked_at"]) != nil else { return false }
        if boolValue(record["is_active"]) == true { return false }
        if let raw = stringValue(record["updated_at"]),
           let updated = SupabaseDateParser.parse(raw),
           updated < sessionStartedAt {
            return false
        }
        return recordMatchesSession(record)
    }

    private func recordMatchesSession(_ record: [String: Any]) -> Bool {
        guard let session else { return false }
        let network = stringValue(record["network_id"]) ?? ""
        let trip = stringValue(record["trip_id"]) ?? ""
        let date = stringValue(record["service_date"]) ?? ""
        guard SupabaseService.normalizedNetworkId(network)
                == SupabaseService.normalizedNetworkId(session.networkId) else {
            return false
        }
        guard trip == session.tripId else { return false }
        return date.isEmpty || date == session.serviceDate
    }

    private func resumeAfterRemoteRevoke() async throws {
        guard let session else { return }
        // false = aucune ligne encore (1re connexion). true = revoke levé.
        _ = try await SupabaseService.shared.rpcBool(
            "resume_admin_trip_live_gps",
            params: [
                "p_network_id": session.networkId,
                "p_trip_id": session.tripId,
                "p_service_date": session.serviceDate,
            ]
        )
    }

    private func isRemoteRevoked() async -> Bool {
        guard let session else { return false }
        if Date().timeIntervalSince(sessionStartedAt) < 4 { return false }
        let rows: [AdminTripLiveGpsRevokeRow] = (try? await SupabaseService.shared.fetch(
            from: Self.tableName,
            query: [
                "network_id": "eq.\(session.networkId)",
                "trip_id": "eq.\(session.tripId)",
                "service_date": "eq.\(session.serviceDate)",
            ],
            select: "is_active,revoked_at"
        )) ?? []
        guard let row = rows.first else { return false }
        let revoked = row.revokedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return revoked && row.isActive == false
    }

    private func upsertRemote(_ fix: AdminTripLiveGpsFix) {
        if !fix.isActive || !fix.isFresh {
            remoteFixes.removeAll {
                SupabaseService.tripIdsMatch($0.tripId, fix.tripId)
                    && $0.networkId == fix.networkId
            }
            bump()
            return
        }
        if let idx = remoteFixes.firstIndex(where: {
            SupabaseService.tripIdsMatch($0.tripId, fix.tripId)
                && $0.networkId == fix.networkId
        }) {
            remoteFixes[idx] = fix
        } else {
            remoteFixes.append(fix)
        }
        bump()
    }

    private func fix(fromRealtime record: [String: Any]) -> AdminTripLiveGpsFix? {
        guard let networkId = stringValue(record["network_id"]),
              let tripId = stringValue(record["trip_id"]),
              let routeId = stringValue(record["route_id"]),
              let lat = doubleValue(record["latitude"]),
              let lon = doubleValue(record["longitude"]) else {
            return nil
        }
        let updated: Date
        if let raw = stringValue(record["updated_at"]), let date = SupabaseDateParser.parse(raw) {
            updated = date
        } else {
            updated = Date()
        }
        return AdminTripLiveGpsFix(
            networkId: networkId,
            tripId: tripId,
            routeId: routeId,
            directionId: intValue(record["direction_id"]),
            citywayTripId: intValue(record["cityway_trip_id"]),
            serviceDate: stringValue(record["service_date"]) ?? DateFormatter.shortDate.string(from: Date()),
            latitude: lat,
            longitude: lon,
            bearing: doubleValue(record["bearing"]),
            speed: doubleValue(record["speed"]),
            accuracy: doubleValue(record["accuracy"]),
            adminUserId: stringValue(record["admin_user_id"]) ?? "",
            isActive: boolValue(record["is_active"]) ?? true,
            updatedAt: updated
        )
    }

    private func stringValue(_ raw: Any?) -> String? {
        if let value = raw as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let value = raw as? NSNumber { return value.stringValue }
        return nil
    }

    private func doubleValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? NSNumber { return value.doubleValue }
        if let value = raw as? String { return Double(value) }
        return nil
    }

    private func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    private func boolValue(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let value = raw as? NSNumber { return value.boolValue }
        if let value = raw as? String {
            return value == "true" || value == "t" || value == "1"
        }
        return nil
    }

    private func bump() {
        revision &+= 1
    }

    private func observeLifecycle() {
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if AdminTripLiveGpsControl.consumeDisconnectRequest() {
                    await self.disconnect()
                    return
                }
                if !self.watchedNetworkId.isEmpty {
                    self.startRealtime()
                    await self.reloadRemote()
                }
                if self.session != nil {
                    self.pausedByBackground = false
                    self.manager.startUpdatingLocation()
                    self.manager.startUpdatingHeading()
                    self.startHeartbeat()
                    self.pinLiveActivityIfNeeded()
                }
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.keepBroadcastingInBackground()
            }
        }
        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .adminTripLiveGpsDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.session != nil else { return }
                _ = AdminTripLiveGpsControl.consumeDisconnectRequest()
                await self.disconnect()
            }
        }
    }

    /// Écran verrouillé : on continue le GPS. Couper `is_active` faisait
    /// disparaître le bus pour tout le monde.
    private func keepBroadcastingInBackground() {
        guard session != nil else { return }
        if AdminTripLiveGpsControl.peekDisconnectRequest() {
            Task { await disconnect() }
            return
        }
        pausedByBackground = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
        startHeartbeat()
        pinLiveActivityIfNeeded()
    }

    nonisolated static func isLiveGpsNotification(_ request: UNNotificationRequest) -> Bool {
        if request.identifier == notificationId { return true }
        return request.content.categoryIdentifier == notificationCategoryId
    }

    static func handleNotificationResponse(_ response: UNNotificationResponse) async {
        switch response.actionIdentifier {
        case disconnectActionId:
            await shared.disconnect()
        case UNNotificationDismissActionIdentifier:
            break
        default:
            break
        }
    }

    static func registerNotificationCategory() {
        Task { await installNotificationCategory() }
    }

    private static func installNotificationCategory() async {
        let disconnect = UNNotificationAction(
            identifier: disconnectActionId,
            title: "Se déconnecter",
            options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: notificationCategoryId,
            actions: [disconnect],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "Position instantanée",
            options: []
        )
        let center = UNUserNotificationCenter.current()
        let existing = await withCheckedContinuation { continuation in
            center.getNotificationCategories { continuation.resume(returning: $0) }
        }
        var next = existing
        next.insert(category)
        center.setNotificationCategories(next)
    }

    private func ensurePersistentNotification() {
        guard session != nil else { return }
        if liveActivity != nil { return }
        let now = Date()
        if let last = lastNotificationEnsureAt, now.timeIntervalSince(last) < 8 { return }
        lastNotificationEnsureAt = now
        Task {
            if AdminTripLiveGpsControl.consumeDisconnectRequest() {
                await self.disconnect()
                return
            }
            if self.liveActivity != nil { return }
            let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
            if delivered.contains(where: { $0.request.identifier == Self.notificationId }) {
                return
            }
            await MainActor.run { self.pinPersistentNotification() }
        }
    }

    private func mergedLiveActivityState(from session: AdminTripLiveGpsSession) -> AdminTripLiveGpsAttributes.ContentState {
        var state = session.liveActivityState
        state.nextStopName = nextStopName
        state.minutesToTerminus = minutesToTerminus
        state.progress = tripProgress
        state.passedStops = passedStops
        state.totalStops = totalStops
        return state
    }

    private func pushLiveActivityState(force: Bool) async {
        guard let session else { return }
        if !force, let last = lastLiveActivityPushAt, Date().timeIntervalSince(last) < 1.2 {
            return
        }
        guard let activity = liveActivity ?? Activity<AdminTripLiveGpsAttributes>.activities.first(where: {
            $0.activityState == .active
        }) else { return }
        liveActivity = activity
        lastLiveActivityPushAt = Date()
        let state = mergedLiveActivityState(from: session)
        await activity.update(.init(state: state, staleDate: Date().addingTimeInterval(120)))
    }

    private func startLiveSessionPresentation() async {
        unpinPersistentNotification()
        await AdminTripLiveGpsControl.endAllLiveActivities()
        liveActivity = nil
        guard let session else { return }
        if AdminTripLiveGpsControl.peekDisconnectRequest() {
            await disconnect()
            return
        }
        let state = mergedLiveActivityState(from: session)
        let attributes = AdminTripLiveGpsAttributes(
            routeId: session.routeId,
            tripId: session.tripId
        )
        do {
            liveActivity = try Activity.request(
                attributes: attributes,
                content: .init(state: state, staleDate: Date().addingTimeInterval(6 * 3600)),
                pushType: nil
            )
        } catch {
            pinPersistentNotification()
        }
    }

    private func pinLiveActivityIfNeeded() {
        if AdminTripLiveGpsControl.peekDisconnectRequest() {
            Task { await disconnect() }
            return
        }
        if liveActivity != nil { return }
        if let existing = Activity<AdminTripLiveGpsAttributes>.activities.first(where: { $0.activityState == .active }) {
            liveActivity = existing
            return
        }
        Task { await startLiveSessionPresentation() }
    }

    private func pinPersistentNotification() {
        guard let session else {
            unpinPersistentNotification()
            return
        }
        Self.registerNotificationCategory()
        lastNotificationEnsureAt = Date()
        let body = session.notificationBody
        Task {
            await Self.installNotificationCategory()
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .badge])
            }
            let content = UNMutableNotificationContent()
            content.title = "Position instantanée"
            content.body = body
            content.categoryIdentifier = Self.notificationCategoryId
            content.threadIdentifier = Self.notificationId
            content.sound = nil
            content.userInfo = ["type": "admin_trip_live_gps"]
            if #available(iOS 15.0, *) {
                content.interruptionLevel = .active
            }
            let request = UNNotificationRequest(
                identifier: Self.notificationId,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    private func unpinPersistentNotification() {
        lastNotificationEnsureAt = nil
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationId])
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationId])
    }
}
