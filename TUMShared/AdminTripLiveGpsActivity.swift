import Foundation
import SwiftUI
import ActivityKit
import AppIntents

extension Notification.Name {
    static let adminTripLiveGpsDisconnect = Notification.Name("adminTripLiveGpsDisconnect")
}

struct AdminTripLiveGpsAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var lineNumber: String
        var originName: String
        var destinationName: String
        var isLive: Bool
        var lineColorHex: String
        var lineTextColorHex: String
        var nextStopName: String
        var minutesToTerminus: Int
        var progress: Double
        var passedStops: Int
        var totalStops: Int

        var routeLabel: String {
            let line = lineNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? "Ligne" : "Ligne \(line)"
        }

        var lineColor: Color {
            Color(liveActivityHex: lineColorHex)
                ?? Color(red: 37 / 255, green: 99 / 255, blue: 235 / 255)
        }

        var badgeColor: Color {
            Color(liveActivityHex: Self.darkenedHex(lineColorHex, amount: 0.16))
                ?? lineColor
        }

        var onBadge: Color {
            Color.contrastingText(onHex: Self.darkenedHex(lineColorHex, amount: 0.16))
        }

        var onColor: Color {
            if let custom = Color(liveActivityHex: lineTextColorHex) {
                return custom
            }
            return Color.contrastingText(onHex: lineColorHex)
        }

        var compactMinutesLabel: String {
            if minutesToTerminus <= 0 { return "Arr." }
            return "\(minutesToTerminus)"
        }

        init(
            lineNumber: String,
            originName: String,
            destinationName: String,
            isLive: Bool,
            lineColorHex: String = "",
            lineTextColorHex: String = "",
            nextStopName: String = "",
            minutesToTerminus: Int = 0,
            progress: Double = 0,
            passedStops: Int = 0,
            totalStops: Int = 0
        ) {
            self.lineNumber = lineNumber
            self.originName = originName
            self.destinationName = destinationName
            self.isLive = isLive
            self.lineColorHex = Self.normalizedHex(lineColorHex)
            self.lineTextColorHex = Self.normalizedHex(lineTextColorHex)
            self.nextStopName = nextStopName
            self.minutesToTerminus = max(0, minutesToTerminus)
            self.progress = min(max(progress, 0), 1)
            self.passedStops = max(0, passedStops)
            self.totalStops = max(0, totalStops)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            lineNumber = try container.decodeIfPresent(String.self, forKey: .lineNumber) ?? ""
            originName = try container.decodeIfPresent(String.self, forKey: .originName) ?? ""
            destinationName = try container.decodeIfPresent(String.self, forKey: .destinationName) ?? ""
            isLive = try container.decodeIfPresent(Bool.self, forKey: .isLive) ?? true
            lineColorHex = Self.normalizedHex(
                try container.decodeIfPresent(String.self, forKey: .lineColorHex) ?? ""
            )
            lineTextColorHex = Self.normalizedHex(
                try container.decodeIfPresent(String.self, forKey: .lineTextColorHex) ?? ""
            )
            nextStopName = try container.decodeIfPresent(String.self, forKey: .nextStopName) ?? ""
            minutesToTerminus = try container.decodeIfPresent(Int.self, forKey: .minutesToTerminus) ?? 0
            progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0
            passedStops = try container.decodeIfPresent(Int.self, forKey: .passedStops) ?? 0
            totalStops = try container.decodeIfPresent(Int.self, forKey: .totalStops) ?? 0
        }

        private static func normalizedHex(_ value: String) -> String {
            var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if hex.hasPrefix("#") { hex.removeFirst() }
            hex = hex.uppercased()
            guard hex.count == 6, UInt64(hex, radix: 16) != nil else { return "" }
            return hex
        }

        static func darkenedHex(_ value: String, amount: Double) -> String {
            let hex = normalizedHex(value)
            guard hex.count == 6, let raw = UInt64(hex, radix: 16) else { return hex }
            let factor = max(0, min(1, 1 - amount))
            let r = Int(Double((raw >> 16) & 0xFF) * factor)
            let g = Int(Double((raw >> 8) & 0xFF) * factor)
            let b = Int(Double(raw & 0xFF) * factor)
            return String(format: "%02X%02X%02X", r, g, b)
        }
    }

    var routeId: String
    var tripId: String
}

enum AdminTripLiveGpsControl {
    private static let darwinName = AppGroupConstants.adminTripLiveGpsDisconnectDarwin as CFString
    private static let observerLock = NSLock()
    private static var didStartDarwinObserver = false

    static func requestDisconnect() {
        let defaults = UserDefaults(suiteName: AppGroupConstants.suiteName)
        defaults?.set(true, forKey: AppGroupConstants.adminTripLiveGpsDisconnectKey)
        defaults?.synchronize()
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinName),
            nil,
            nil,
            true
        )
        NotificationCenter.default.post(name: .adminTripLiveGpsDisconnect, object: nil)
    }

    static func peekDisconnectRequest() -> Bool {
        UserDefaults(suiteName: AppGroupConstants.suiteName)?
            .bool(forKey: AppGroupConstants.adminTripLiveGpsDisconnectKey) == true
    }

    static func clearDisconnectRequest() {
        let defaults = UserDefaults(suiteName: AppGroupConstants.suiteName)
        defaults?.set(false, forKey: AppGroupConstants.adminTripLiveGpsDisconnectKey)
        defaults?.synchronize()
    }

    static func consumeDisconnectRequest() -> Bool {
        guard peekDisconnectRequest() else { return false }
        clearDisconnectRequest()
        return true
    }

    static func startDarwinObserverIfNeeded() {
        observerLock.lock()
        defer { observerLock.unlock() }
        guard !didStartDarwinObserver else { return }
        didStartDarwinObserver = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .adminTripLiveGpsDisconnect,
                        object: nil
                    )
                }
            },
            darwinName,
            nil,
            .deliverImmediately
        )
    }

    static func endAllLiveActivities() async {
        for activity in Activity<AdminTripLiveGpsAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

struct DisconnectAdminTripLiveGpsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Se déconnecter"
    static var description: IntentDescription = "Arrête la position instantanée de ce trajet."

    func perform() async throws -> some IntentResult {
        AdminTripLiveGpsControl.requestDisconnect()
        await AdminTripLiveGpsControl.endAllLiveActivities()
        return .result()
    }
}

extension Color {
    init?(liveActivityHex: String) {
        var hex = liveActivityHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    static func contrastingText(onHex hex: String) -> Color {
        var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let value = UInt64(h, radix: 16) else { return .white }
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62 ? .black : .white
    }
}
