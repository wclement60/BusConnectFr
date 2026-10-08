import Foundation

// MARK: - Supabase Realtime Client (Phoenix Channels over WebSocket)
//
// Implémentation minimale du protocole Phoenix WebSocket utilisé par Supabase Realtime.
// Souscrit aux événements postgres_changes (INSERT par défaut, ou INSERT/UPDATE/DELETE)
// et appelle un callback pour chaque changement.
//
// Protocole :
//   1. Connexion WSS à wss://<project>.supabase.co/realtime/v1/websocket?apikey=...&vsn=1.0.0
//   2. Join du channel "realtime:public:<table>" avec postgres_changes config
//   3. Heartbeat toutes les 30s pour maintenir la connexion
//   4. Réception d'événements "postgres_changes" (INSERT)

final class SupabaseRealtimeClient: NSObject {

    // MARK: - Types

    struct InsertEvent {
        let table: String
        let record: [String: Any]
    }

    struct ChangeEvent {
        enum Kind: String {
            case insert = "INSERT"
            case update = "UPDATE"
            case delete = "DELETE"
        }

        let table: String
        let kind: Kind
        let record: [String: Any]
    }

    // MARK: - Properties

    private let table: String
    private let schema: String
    private let postgresEventNames: [String]
    private let accessToken: String?
    private let filter: String?
    private let onChange: (ChangeEvent) -> Void

    private var webSocketTask: URLSessionWebSocketTask?
    private var heartbeatTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var refCounter = 0
    private var isConnected = false
    private var shouldReconnect = true

    private lazy var session: URLSession = URLSession(configuration: .default)

    // MARK: - Init

    init(table: String, schema: String = "public", onInsert: @escaping (InsertEvent) -> Void) {
        self.table = table
        self.schema = schema
        self.postgresEventNames = ["INSERT"]
        self.accessToken = nil
        self.filter = nil
        self.onChange = { change in
            guard change.kind == .insert else { return }
            onInsert(InsertEvent(table: change.table, record: change.record))
        }
    }

    init(
        table: String,
        schema: String = "public",
        events: [String],
        accessToken: String? = nil,
        filter: String? = nil,
        onChange: @escaping (ChangeEvent) -> Void
    ) {
        self.table = table
        self.schema = schema
        self.postgresEventNames = events.isEmpty ? ["*"] : events
        self.accessToken = accessToken
        self.filter = filter
        self.onChange = onChange
    }

    // MARK: - Lifecycle

    func connect() {
        shouldReconnect = true
        openConnection()
    }

    func disconnect() {
        shouldReconnect = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        isConnected = false
    }

    // MARK: - Connection

    private func openConnection() {
        guard let host = URLComponents(string: Config.supabaseURL)?.host else { return }
        guard var components = URLComponents(string: "wss://\(host)/realtime/v1/websocket") else { return }
        components.queryItems = [
            URLQueryItem(name: "apikey", value: Config.supabaseAnonKey),
            URLQueryItem(name: "vsn", value: "1.0.0")
        ]
        guard let url = components.url else { return }

        var request = URLRequest(url: url)
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        let bearer = accessToken ?? Config.supabaseAnonKey
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")

        webSocketTask = session.webSocketTask(with: request)
        webSocketTask?.resume()

        startReceiving()
        joinChannel()
        startHeartbeat()
    }

    // MARK: - Channel

    private func joinChannel() {
        refCounter += 1
        let channelTopic = "realtime:\(schema):\(table)"
        var payload: [String: Any] = [
            "config": [
                "broadcast": ["ack": false, "self": false],
                "presence": ["key": ""],
                "postgres_changes": postgresEventNames.map { eventName -> [String: Any] in
                    var item: [String: Any] = [
                        "event": eventName,
                        "schema": schema,
                        "table": table
                    ]
                    if let filter, !filter.isEmpty {
                        item["filter"] = filter
                    }
                    return item
                }
            ]
        ]
        if let accessToken, !accessToken.isEmpty {
            payload["access_token"] = accessToken
        }
        let message: [String: Any] = [
            "topic": channelTopic,
            "event": "phx_join",
            "payload": payload,
            "ref": String(refCounter)
        ]
        send(message)
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                guard let self, !Task.isCancelled else { break }
                self.refCounter += 1
                self.send([
                    "topic": "phoenix",
                    "event": "heartbeat",
                    "payload": [:] as [String: Any],
                    "ref": String(self.refCounter)
                ])
            }
        }
    }

    // MARK: - Receive loop

    private func startReceiving() {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let message = try await self.webSocketTask?.receive()
                    switch message {
                    case .string(let text):
                        self.handleMessage(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleMessage(text)
                        }
                    default:
                        break
                    }
                } catch {
                    guard !Task.isCancelled else { break }
                    print("🔌 Realtime WebSocket déconnecté : \(error.localizedDescription)")
                    self.isConnected = false
                    if self.shouldReconnect {
                        self.scheduleReconnect()
                    }
                    break
                }
            }
        }
    }

    // MARK: - Message parsing

    private func handleMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        let event = json["event"] as? String
        let topic = json["topic"] as? String

        switch event {
        case "phx_reply":
            if let payload = json["payload"] as? [String: Any],
               let status = payload["status"] as? String {
                if status == "ok" {
                    isConnected = true
                    print("✅ Realtime souscription OK sur \(topic ?? "?")")
                } else {
                    print("⚠️ Realtime souscription status: \(status)")
                }
            }

        case "postgres_changes":
            guard let payload = json["payload"] as? [String: Any] else { return }
            let data = (payload["data"] as? [String: Any]) ?? payload
            guard let eventType = (data["eventType"] as? String) ?? (data["type"] as? String),
                  let kind = ChangeEvent.Kind(rawValue: eventType)
            else { return }
            guard let record = (data["new"] as? [String: Any])
                    ?? (data["record"] as? [String: Any])
                    ?? (data["old"] as? [String: Any])
                    ?? (data["old_record"] as? [String: Any])
            else { return }
            let change = ChangeEvent(table: table, kind: kind, record: record)
            DispatchQueue.main.async { [weak self] in
                self?.onChange(change)
            }

        default:
            break
        }
    }

    // MARK: - Send

    private func send(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8)
        else { return }
        webSocketTask?.send(.string(text)) { error in
            if let error {
                print("⚠️ Realtime send error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Reconnect

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            guard let self, !Task.isCancelled, self.shouldReconnect else { return }
            print("🔄 Tentative de reconnexion Realtime…")
            self.openConnection()
        }
    }
}
