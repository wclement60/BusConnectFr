import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Présence des membres TUM : au plus un heartbeat toutes les 90 s au premier plan.
/// Le direct transmet membres et invités via Broadcast ; la navigation ne déclenche pas d’écriture SQL.
/// Une seule transition « away » peut s'ajouter au passage en arrière-plan.
@MainActor
final class NativeAppTrackingStore {
    static let shared = NativeAppTrackingStore()

    private static let heartbeatSeconds: TimeInterval = 90
    private static let maximumBackoffSeconds: TimeInterval = 300

    private let liveSender: NativeAppLivePresenceSender
    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private var heartbeatTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var timerGeneration = 0
    private var identityGeneration = 0
    private var memberId: String?
    private var nextHeartbeatAt: Date?
    private var consecutiveFailures = 0
    private var currentScreen = NativeAppScreen.home.path
    private var isRunning = false
    private var scenePhase = ScenePhase.active
    private var hasUnreportedOnlinePing = false
    private var pendingAway = false
    private var pendingDisconnect: (userId: String, generation: Int)?

    static var platform: String {
        #if os(iOS)
        return "ios"
        #else
        return "android"
        #endif
    }

    private init(
        liveSender: NativeAppLivePresenceSender? = nil,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping (TimeInterval) async throws -> Void = { interval in
            try await Task.sleep(nanoseconds: UInt64(max(0, interval) * 1_000_000_000))
        }
    ) {
        self.liveSender = liveSender ?? NativeAppLivePresenceSender()
        self.now = now
        self.sleep = sleep
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        liveSender.start()
        if let userId = AuthStore.shared.currentUser?.id, userId != memberId {
            handleUserDidSignIn(userId: userId)
        }
        drainPendingWork()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        liveSender.stop()
        cancelHeartbeat()
        pendingAway = true
        drainPendingWork()
    }

    func handleScenePhase(_ phase: ScenePhase) {
        scenePhase = phase
        liveSender.handleScenePhase(phase)
        switch phase {
        case .active:
            pendingAway = false
            drainPendingWork()
        case .inactive:
            // Une autorisation système ou le centre de contrôle ne ferme pas la session.
            cancelHeartbeat()
        case .background:
            cancelHeartbeat()
            pendingAway = true
            drainPendingWork()
        @unknown default:
            cancelHeartbeat()
        }
    }

    /// Le direct coalesce les écrans à une seconde ; la BDD conserve son intervalle de 90 s.
    func setScreen(_ path: String) {
        guard !path.isEmpty else { return }
        currentScreen = path
        liveSender.setScreen(path)
        GoogleAnalyticsService.shared.logScreenView(path)
    }

    func setCurrentTab(_ tab: Int) {
        setScreen(NativeAppScreen.path(forTab: tab))
    }

    /// Renvoie l'écran courant vers GA (ex. après acceptation RGPD).
    func refreshAnalyticsScreen() {
        GoogleAnalyticsService.shared.logScreenView(currentScreen)
    }

    func recordActivity() {
        // La présence reflète l'app au premier plan, même si le membre lit longtemps.
        // Aucun minuteur d'inactivité ni ping supplémentaire au toucher.
        drainPendingWork()
    }

    func handleUserDidSignIn(userId: String) {
        GoogleAnalyticsService.shared.syncUserId(userId)
        guard !userId.isEmpty else { return }
        liveSender.signIn(userId: userId)
        guard memberId != userId else {
            // currentUser est aussi republié pendant les mises à jour du profil.
            drainPendingWork()
            return
        }
        identityGeneration += 1
        cancelHeartbeat()
        requestTask?.cancel()
        pendingDisconnect = nil
        memberId = userId
        nextHeartbeatAt = nil
        consecutiveFailures = 0
        hasUnreportedOnlinePing = false
        pendingAway = false
        drainPendingWork()
    }

    func handleUserDidSignOut() {
        GoogleAnalyticsService.shared.syncUserId(nil)
        liveSender.signOut()
        // Capturer l'identité avant que AuthStore vide currentUser, sans la relire plus tard.
        guard let signedOutUserId = memberId else { return }
        identityGeneration += 1
        cancelHeartbeat()
        requestTask?.cancel()
        memberId = nil
        pendingAway = false
        hasUnreportedOnlinePing = false
        pendingDisconnect = (signedOutUserId, identityGeneration)
        drainPendingWork()
    }

    // MARK: - Ordonnancement (un minuteur et une requête au maximum)

    private func cancelHeartbeat() {
        timerGeneration += 1
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func drainPendingWork() {
        // Même annulée, une requête en cours doit se terminer avant la suivante.
        // Son résultat ne peut modifier l'état d'une nouvelle identité.
        guard requestTask == nil else { return }
        if let disconnect = pendingDisconnect {
            pendingDisconnect = nil
            sendDisconnect(userId: disconnect.userId, generation: disconnect.generation)
            return
        }
        if pendingAway, hasUnreportedOnlinePing,
           !isRunning || scenePhase == .background {
            pendingAway = false
            hasUnreportedOnlinePing = false
            sendPing(status: "away")
            return
        }
        scheduleHeartbeat()
    }

    private func scheduleHeartbeat() {
        guard isRunning, scenePhase == .active, let userId = memberId,
              heartbeatTask == nil, requestTask == nil else { return }
        let identity = identityGeneration
        let timer = timerGeneration
        let delay = max(0, (nextHeartbeatAt ?? now()).timeIntervalSince(now()))
        heartbeatTask = Task {
            do {
                if delay > 0 { try await sleep(delay) }
            } catch { return }
            guard !Task.isCancelled, timer == timerGeneration,
                  identity == identityGeneration else { return }
            heartbeatTask = nil
            guard isRunning, scenePhase == .active, memberId == userId,
                  AuthStore.shared.currentUser?.id == userId else { return }
            sendPing(status: "online")
        }
    }

    private func sendPing(status: String) {
        guard requestTask == nil, let userId = memberId,
              AuthStore.shared.currentUser?.id == userId else { return }
        let generation = identityGeneration
        let screen = currentScreen
        let attemptedAt = now()
        if status == "online" {
            nextHeartbeatAt = attemptedAt.addingTimeInterval(Self.heartbeatSeconds)
        }
        let params: [String: Any] = [
            "p_user_id": userId,
            "p_guest_token": NSNull(),
            "p_platform": Self.platform,
            "p_status": status,
            "p_screen": screen,
            "p_app_version": appVersion,
            "p_os_version": osVersion,
        ]
        requestTask = Task {
            var succeeded = false
            do {
                guard !Task.isCancelled, generation == identityGeneration,
                      AuthStore.shared.currentUser?.id == userId else {
                    requestTask = nil
                    drainPendingWork()
                    return
                }
                try await SupabaseService.shared.rpcVoid("tum_native_track_ping", params: params)
                succeeded = true
            } catch {
                // Pas de relance immédiate : les erreurs espacent les heartbeats.
            }
            requestTask = nil
            if !Task.isCancelled, generation == identityGeneration, status == "online" {
                if succeeded {
                    consecutiveFailures = 0
                    hasUnreportedOnlinePing = true
                } else {
                    consecutiveFailures = min(consecutiveFailures + 1, 3)
                    let backoff = min(
                        Self.heartbeatSeconds * pow(2, Double(consecutiveFailures - 1)),
                        Self.maximumBackoffSeconds
                    )
                    nextHeartbeatAt = now().addingTimeInterval(backoff)
                }
            }
            drainPendingWork()
        }
    }

    private func sendDisconnect(userId: String, generation: Int) {
        requestTask = Task {
            if !Task.isCancelled, generation == identityGeneration,
               memberId == nil,
               AuthStore.shared.currentUser == nil || AuthStore.shared.currentUser?.id == userId {
                try? await SupabaseService.shared.rpcVoid("tum_native_track_disconnect", params: [
                    "p_user_id": userId,
                    "p_guest_token": NSNull(),
                ])
            }
            requestTask = nil
            drainPendingWork()
        }
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
    }

    private var osVersion: String {
        #if canImport(UIKit)
        return UIDevice.current.systemVersion
        #else
        return "unknown"
        #endif
    }
}

// MARK: - Écrans

enum NativeAppScreen: String {
    case home
    case trips
    case alerts
    case profile
    case admin
    case menu
    case timetable
    case map
    case itinerary
    case auth
    case mouvementSocial
    case connectPlusSupporters
    case blogs

    var path: String {
        switch self {
        case .home: return "/app/home"
        case .trips: return "/app/trips"
        case .alerts: return "/app/alerts"
        case .profile: return "/app/profile"
        case .admin: return "/app/admin"
        case .menu: return "/app/menu"
        case .timetable: return "/app/timetable"
        case .map: return "/app/map"
        case .itinerary: return "/app/itinerary"
        case .auth: return "/app/auth"
        case .mouvementSocial: return "/app/mouvement-social"
        case .connectPlusSupporters: return "/app/connect-plus-supporters"
        case .blogs: return "/app/blogs"
        }
    }

    static func blogPost(slug: String) -> String {
        "/app/blogs/\(slug)"
    }

    static func mouvementSocialPath(_ slug: String) -> String {
        "/app/ms/\(slug)"
    }

    static func path(forTab tab: Int) -> String {
        switch tab {
        case 0: return NativeAppScreen.home.path
        case 1: return NativeAppScreen.trips.path
        case 2: return NativeAppScreen.profile.path
        default: return NativeAppScreen.home.path
        }
    }

    static func adminPage(_ destination: AdminDestination) -> String {
        "/app/admin/\(destination.rawValue)"
    }

    static func networkLines(_ networkId: String) -> String {
        "/app/network/\(networkId)/lines"
    }

    static func timetable(networkId: String, lineId: String) -> String {
        "/app/timetable/\(networkId)/\(lineId)"
    }

    static func stopSchedule(networkId: String, stopId: String) -> String {
        "/app/stop/\(networkId)/\(stopId)"
    }

    static func routeMap(networkId: String, lineId: String) -> String {
        "/app/route-map/\(networkId)/\(lineId)"
    }
}

// MARK: - Présence en direct (Broadcast + historique invité borné à 90 s)

/// Un seul envoi en vol, un seul écran en attente et un seul minuteur.
/// Les pannes n'accélèrent jamais les heartbeats persistés par NativeAppTrackingStore.
@MainActor
final class NativeAppLivePresenceSender {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    private struct Ticket {
        let value: String
        let expiresAt: Date
    }
    private enum Identity: Equatable {
        case member(String)
        case guest(UUID)
    }
    private struct Event {
        let sessionId: UUID
        let identity: Identity
        let connectedAt: Date
        let currentPage: String
        let status: String
        let sequence: Int
        // Permet le dernier offline après suppression de l'identité locale.
        let departureTicket: Ticket?
    }
    private struct TicketResponse: Decodable {
        let ticket: String
        let expiresAt: String
        let heartbeatSeconds: Double
        let minEventIntervalMs: Double
    }
    private enum Outcome {
        case sent
        case superseded
        case failed(retryAfter: TimeInterval?)
    }

    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private let currentUserId: @MainActor () -> String?
    private let credentials: @MainActor () async -> (userId: String, jwt: String)?
    private let transport: Transport
    private let jitter: () -> TimeInterval
    private let version: String
    private let guestToken: () -> UUID
    private var identity: Identity?
    private var needsNewGuestSession = false
    private var sessionId: UUID?
    private var connectedAt = Date()
    private var sequence = 0
    private var ticket: Ticket?
    private var currentPage = NativeAppScreen.home.path
    private var isRunning = false
    private var phase = ScenePhase.active
    private var requestedStatus: String?
    private var pending: Event?
    // Une seule fermeture, prioritaire sur la nouvelle identité (aucune file illimitée).
    private var pendingDeparture: Event?
    private var requestTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var timerGeneration = 0
    private var lastAttemptAt: Date?
    private var retryAt: Date?
    private var heartbeatAt: Date?
    private var failures = 0
    private var nextGuestPersistenceAt: Date?
    private static let guestPersistenceSeconds: TimeInterval = 90
    private var heartbeatSeconds: TimeInterval = 30
    private var minEventInterval: TimeInterval = 1

    init(
        now: @escaping () -> Date = Date.init,
        sleep: @escaping (TimeInterval) async throws -> Void = { interval in
            try await Task.sleep(nanoseconds: UInt64(max(0, interval) * 1_000_000_000))
        },
        currentUserId: @escaping @MainActor () -> String? = { AuthStore.shared.currentUser?.id },
        credentials: (@MainActor () async -> (userId: String, jwt: String)?)? = nil,
        guestToken: (() -> UUID)? = nil,
        transport: @escaping Transport = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, response)
        },
        jitter: @escaping () -> TimeInterval = { Double.random(in: 0...3) },
        appVersion: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
    ) {
        self.now = now
        self.sleep = sleep
        self.currentUserId = currentUserId
        self.credentials = credentials ?? {
            guard let userId = AuthStore.shared.currentUser?.id,
                  let jwt = await SupabaseService.shared.userJwt,
                  AuthStore.shared.currentUser?.id == userId else { return nil }
            return (userId, jwt)
        }
        self.guestToken = guestToken ?? { Self.persistedGuestToken() }
        self.transport = transport
        self.jitter = jitter
        self.version = appVersion
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        if let userId = currentUserId() {
            replaceIdentity(with: .member(userId))
        } else {
            replaceIdentity(with: .guest(guestToken()))
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if case .guest? = identity { needsNewGuestSession = true }
        enqueueDeparture()
    }

    func signIn(userId: String) {
        guard !userId.isEmpty else { return }
        replaceIdentity(with: .member(userId))
    }

    func signOut() {
        // AuthStore appelle aussi ce hook avant de vider currentUser. La requête
        // asynchrone revalide l'état d'authentification avant tout envoi invité.
        replaceIdentity(with: .guest(guestToken()))
    }

    private func replaceIdentity(with newIdentity: Identity) {
        let restartsGuest: Bool
        if case .guest = newIdentity { restartsGuest = needsNewGuestSession } else { restartsGuest = false }
        guard identity != newIdentity || restartsGuest else {
            if isForeground, requestedStatus != "online" { enqueueOnline() }
            return
        }
        // Conserver le ticket de l'ancienne identité avant de l'effacer. La
        // fermeture part avant le nouveau online, même si l'ancien est en vol.
        enqueueDeparture(drainImmediately: false)
        cancelTimer()
        identity = newIdentity
        needsNewGuestSession = false
        sessionId = UUID()
        connectedAt = now()
        sequence = 0
        ticket = nil
        pending = nil
        requestedStatus = nil
        heartbeatAt = nil
        retryAt = nil
        lastAttemptAt = nil
        failures = 0
        nextGuestPersistenceAt = nil
        currentPage = NativeAppScreen.home.path
        if isForeground { enqueueOnline() } else { drain() }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        let previousPhase = self.phase
        self.phase = phase
        switch phase {
        case .active:
            if previousPhase != .active, isRunning {
                if needsNewGuestSession, case .guest(let token)? = identity {
                    // Une fermeture invitée est définitive côté serveur : ouvrir
                    // une nouvelle session, avec le même pseudonyme local.
                    replaceIdentity(with: .guest(token))
                } else {
                    enqueueOnline()
                }
            }
        case .inactive:
            cancelTimer()
            if pending?.status == "online" { pending = nil }
        case .background:
            if case .guest? = identity { needsNewGuestSession = true }
            enqueueDeparture()
        @unknown default:
            cancelTimer()
        }
    }

    func setScreen(_ page: String) {
        guard !page.isEmpty, page != currentPage else { return }
        currentPage = page
        if isForeground { enqueueOnline() }
    }

    private var isForeground: Bool { isRunning && phase == .active }

    private func event(status: String, departureTicket: Ticket? = nil) -> Event? {
        guard let identity, let sessionId else { return nil }
        sequence += 1
        return Event(sessionId: sessionId, identity: identity, connectedAt: connectedAt,
                     currentPage: currentPage, status: status, sequence: sequence,
                     departureTicket: departureTicket)
    }

    private func enqueueOnline() {
        guard isForeground, let event = event(status: "online") else { return }
        if pendingDeparture?.sessionId == event.sessionId { pendingDeparture = nil }
        requestedStatus = "online"
        pending = event
        drain()
    }

    private func enqueueDeparture(drainImmediately: Bool = true) {
        cancelTimer()
        heartbeatAt = nil
        if pending?.status == "online" { pending = nil }
        guard requestedStatus == "online", let departure = event(status: "offline", departureTicket: ticket) else { return }
        requestedStatus = "offline"
        // Une identité remplacée avant son premier ticket n'a jamais été publiée.
        // Elle ne doit pas écraser une ancienne fermeture déjà en attente.
        if pendingDeparture == nil || departure.departureTicket != nil {
            pendingDeparture = departure
        }
        if drainImmediately { drain() }
    }

    private func matches(_ event: Event) -> Bool {
        event.sessionId == sessionId && event.identity == identity
    }

    private func canSendOnline(_ event: Event) -> Bool {
        guard isForeground, matches(event) else { return false }
        switch event.identity {
        case .member(let userId): return currentUserId() == userId
        case .guest: return currentUserId() == nil
        }
    }

    private func cancelTimer() {
        timerGeneration += 1
        timerTask?.cancel()
        timerTask = nil
    }

    private func drain() {
        guard requestTask == nil else { return }
        cancelTimer()
        if let departure = pendingDeparture {
            pendingDeparture = nil
            // Aucun ticket n'est créé ou renouvelé pour une fermeture.
            let departureTicket = departure.departureTicket ?? (matches(departure) ? ticket : nil)
            if let departureTicket, departureTicket.expiresAt > now() {
                send(departure, departureTicket: departureTicket)
            } else {
                drain()
            }
            return
        }
        if let event = pending {
            // L'état @Published peut encore être l'ancien dans onReceive.
            // L'identité auth est vérifiée dans la Task, après cette transition UI.
            guard isForeground, matches(event) else {
                pending = nil
                return
            }
            let earliest = max(lastAttemptAt?.addingTimeInterval(minEventInterval) ?? now(), retryAt ?? now())
            if earliest > now() {
                schedule(at: earliest)
            } else {
                pending = nil
                send(event, departureTicket: nil)
            }
        } else if isForeground, let heartbeatAt, identity != nil {
            if heartbeatAt <= now() {
                enqueueOnline()
            } else {
                schedule(at: heartbeatAt)
            }
        }
    }

    private func schedule(at deadline: Date) {
        let generation = timerGeneration
        let delay = max(0, deadline.timeIntervalSince(now()))
        timerTask = Task {
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, generation == timerGeneration else { return }
            timerTask = nil
            drain()
        }
    }

    private func send(_ event: Event, departureTicket: Ticket?) {
        requestTask = Task {
            let outcome: Outcome
            if event.status == "online", !canSendOnline(event) {
                outcome = .superseded
            } else {
                if matches(event) { lastAttemptAt = now() }
                outcome = await transmit(event, departureTicket: departureTicket)
            }
            requestTask = nil
            if matches(event), event.status == "online" {
                switch outcome {
                case .sent:
                    failures = 0
                    retryAt = nil
                    heartbeatAt = now().addingTimeInterval(heartbeatSeconds + max(0, min(3, jitter())))
                case .failed(let retryAfter):
                    failures = min(failures + 1, 5)
                    let intervals: [TimeInterval] = [2, 5, 15, 30, 60]
                    retryAt = now().addingTimeInterval(max(intervals[failures - 1], retryAfter ?? 0))
                    if isForeground, pending == nil { pending = self.event(status: "online") }
                case .superseded:
                    requestedStatus = nil
                    heartbeatAt = nil
                }
            }
            drain()
        }
    }

    private func transmit(_ event: Event, departureTicket: Ticket?) async -> Outcome {
        if event.status == "offline" {
            guard let departureTicket else { return .superseded }
            // Best effort unique : aucune relance ni travail périodique hors premier plan.
            return await postEvent(event, ticket: departureTicket).outcome
        }
        var renewedAfterUnauthorized = false
        while true {
            guard canSendOnline(event) else { return .superseded }
            if ticket == nil || ticket!.expiresAt.timeIntervalSince(now()) <= 30 {
                let result = await obtainTicket(for: event)
                switch result {
                case .sent: break
                case .failed, .superseded: return result
                }
            }
            guard canSendOnline(event), let ticket else { return .superseded }
            let result = await postEvent(event, ticket: ticket)
            if result.statusCode == 401, !renewedAfterUnauthorized, canSendOnline(event) {
                self.ticket = nil
                renewedAfterUnauthorized = true
                continue
            }
            return result.outcome
        }
    }

    private func obtainTicket(for event: Event) async -> Outcome {
        guard canSendOnline(event) else { return .superseded }
        do {
            var body: [String: Any] = [
                "sessionId": event.sessionId.uuidString.lowercased(),
                "connectedAt": Self.format(event.connectedAt),
            ]
            let path: String
            let bearer: String?
            switch event.identity {
            case .member(let userId):
                guard let auth = await credentials(), auth.userId == userId,
                      canSendOnline(event) else { return .superseded }
                path = "ticket"
                bearer = auth.jwt
            case .guest(let token):
                path = "guest-ticket"
                bearer = nil
                body["guestToken"] = token.uuidString.lowercased()
            }
            let request = try request(path: path, bearer: bearer, body: body)
            let (data, response) = try await transport(request)
            guard matches(event) else { return .superseded }
            guard (200..<300).contains(response.statusCode) else {
                return .failed(retryAfter: Self.retryDelay(response, now: now()))
            }
            let result = try JSONDecoder().decode(TicketResponse.self, from: data)
            guard !result.ticket.isEmpty, let expiry = Self.date(result.expiresAt), expiry > now() else {
                return .failed(retryAfter: nil)
            }
            ticket = Ticket(value: result.ticket, expiresAt: expiry)
            heartbeatSeconds = max(30, min(120, result.heartbeatSeconds))
            minEventInterval = max(1, min(60, result.minEventIntervalMs / 1_000))
            return .sent
        } catch {
            return .failed(retryAfter: nil)
        }
    }

    private func postEvent(_ event: Event, ticket: Ticket) async -> (outcome: Outcome, statusCode: Int?) {
        do {
            var body: [String: Any] = [
                "currentPage": event.currentPage,
                "status": event.status,
                "appVersion": version,
                "sequence": event.sequence,
            ]
            if case .guest = event.identity {
                if event.status == "offline" {
                    body["persist"] = true
                } else if matches(event), nextGuestPersistenceAt == nil || nextGuestPersistenceAt! <= now() {
                    body["persist"] = true
                    // Réserver avant la tentative HTTP : une panne, une réponse
                    // 401 ou une navigation rapide ne doit pas accélérer la BDD.
                    nextGuestPersistenceAt = now().addingTimeInterval(Self.guestPersistenceSeconds)
                }
            }
            let request = try request(path: "live", bearer: ticket.value, body: body)
            if matches(event) { lastAttemptAt = now() }
            let (_, response) = try await transport(request)
            if (200..<300).contains(response.statusCode) { return (.sent, response.statusCode) }
            return (.failed(retryAfter: Self.retryDelay(response, now: now())), response.statusCode)
        } catch {
            return (.failed(retryAfter: nil), nil)
        }
    }

    private func request(path: String, bearer: String?, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://www.busconnect.fr/api/native-presence/\(path)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Identifiant aléatoire de cette installation, transmis uniquement au relais
    /// HTTPS. Aucun lien avec IDFA, les modales, le compte ou les données appareil.
    private static func persistedGuestToken() -> UUID {
        let key = "tum_native_presence_guest_id_v1"
        if let stored = UserDefaults.standard.string(forKey: key),
           let token = UUID(uuidString: stored), token.uuid.6 >> 4 == 4,
           token.uuid.8 & 0xC0 == 0x80 {
            return token
        }
        let token = UUID()
        UserDefaults.standard.set(token.uuidString.lowercased(), forKey: key)
        return token
    }

    private static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private static func retryDelay(_ response: HTTPURLResponse, now: Date) -> TimeInterval? {
        guard response.statusCode == 429 || response.statusCode == 503,
              let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = Double(value), seconds.isFinite { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }
}

// MARK: - SwiftUI

extension View {
    /// Déclare l'écran natif courant pour le suivi admin (à placer sur chaque vue racine).
    func trackNativeScreen(_ path: String) -> some View {
        onAppear {
            NativeAppTrackingStore.shared.setScreen(path)
        }
    }
}
