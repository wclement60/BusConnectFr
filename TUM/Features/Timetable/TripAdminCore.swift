import Foundation
import WidgetKit

// MARK: - Modèles

struct AdminTripNotificationRecord: Identifiable, Decodable {
    let id: String
    let networkId: String?
    let tripId: String?
    let notificationDate: String?
    let notificationType: String?
    let reason: String?
    let customMessage: String?
}

enum TripAdminNotificationType: String, CaseIterable, Identifiable {
    case riskDelay = "risk_delay"
    case riskCancellation = "risk_cancellation"
    case gpsAbsence = "gps_absence"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .riskDelay: return "Risque de retard"
        case .riskCancellation: return "Risque de suppression"
        case .gpsAbsence: return "Absence signal GPS"
        }
    }
}

enum TripAdminReasons {
    static let cancellationAndDelay = [
        "Mouvement Social",
        "Retard",
        "Panne de bus",
        "Travaux",
        "Circulation difficile",
        "Intempéries",
        "Absence conducteur",
        "Correspondance TER",
        "Événement sportif",
        "Incident d'exploitation",
        "Accident",
        "Acte d'incivilité",
    ]

    static let notification = [
        "Mouvement Social",
        "Retard",
        "Panne de bus",
        "Travaux",
        "Circulation difficile",
        "Intempéries",
        "Absence conducteur",
        "Correspondance TER",
        "Événement sportif",
        "Incident d'exploitation",
        "Accident",
    ]
}

// MARK: - Payloads REST

private struct CancelledTripInsert: Encodable {
    let network_id: String
    let trip_id: String
    let cancellation_date: String
    let reason: String
}

private struct DelayedTripInsert: Encodable {
    let network_id: String
    let trip_id: String
    let delay_date: String
    let delay_minutes: Int
    let reason: String
}

private struct AdminTripNotificationInsert: Encodable {
    let network_id: String
    let trip_id: String
    let notification_date: String
    let notification_type: String
    let reason: String?
    let custom_message: String?
}

// MARK: - API

enum TripAdminAPI {
    static func fetchNotification(
        networkId: String,
        tripId: String,
        date: String
    ) async -> AdminTripNotificationRecord? {
        do {
            let rows: [AdminTripNotificationRecord] = try await SupabaseService.shared.fetch(
                from: "admin_trip_notifications",
                query: [
                    "network_id": "eq.\(networkId)",
                    "trip_id": "eq.\(tripId)",
                    "notification_date": "eq.\(date)",
                ],
                select: "id,network_id,trip_id,notification_date,notification_type,reason,custom_message",
                order: "created_at.desc",
                limit: 1
            )
            return rows.first
        } catch {
            print("⚠️ fetchNotification:", error.localizedDescription)
            return nil
        }
    }

    static func markTripCancelled(
        networkId: String,
        tripId: String,
        date: String,
        reason: String
    ) async throws {
        do {
            try await SupabaseService.shared.insert(
                into: "cancelled_trips",
                values: CancelledTripInsert(
                    network_id: networkId,
                    trip_id: tripId,
                    cancellation_date: date,
                    reason: reason
                )
            )
        } catch let error as SupabaseError {
            guard case .apiError(_, let code, _, _) = error, code == "23505" else {
                throw error
            }
            // Une nouvelle tentative peut retrouver la suppression déjà enregistrée.
            // Vérifier le même réseau, la même course et le même jour sans modifier
            // le motif existant ni déclencher une seconde notification.
            let existing: [CancelledTrip]? = try? await SupabaseService.shared.fetch(
                from: "cancelled_trips",
                query: [
                    "network_id": "eq.\(networkId)",
                    "trip_id": "eq.\(tripId)",
                    "cancellation_date": "eq.\(date)",
                ],
                select: "trip_id",
                limit: 1
            )
            guard existing?.contains(where: { $0.tripId == tripId }) == true else {
                throw error
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func restoreCancelledTrip(
        networkId: String,
        tripId: String,
        date: String
    ) async throws {
        try await SupabaseService.shared.delete(
            from: "cancelled_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "cancellation_date": "eq.\(date)",
            ]
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func markTripDelayed(
        networkId: String,
        tripId: String,
        date: String,
        delayMinutes: Int,
        reason: String,
        replaceExisting: Bool
    ) async throws {
        if replaceExisting {
            try await removeTripDelay(networkId: networkId, tripId: tripId, date: date)
        }
        try await SupabaseService.shared.insert(
            into: "delayed_trips",
            values: DelayedTripInsert(
                network_id: networkId,
                trip_id: tripId,
                delay_date: date,
                delay_minutes: delayMinutes,
                reason: reason
            )
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func removeTripDelay(
        networkId: String,
        tripId: String,
        date: String
    ) async throws {
        try await SupabaseService.shared.delete(
            from: "delayed_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "delay_date": "eq.\(date)",
            ]
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func createNotification(
        networkId: String,
        tripId: String,
        date: String,
        type: TripAdminNotificationType,
        reason: String?,
        customMessage: String?
    ) async throws {
        try await SupabaseService.shared.insert(
            into: "admin_trip_notifications",
            values: AdminTripNotificationInsert(
                network_id: networkId,
                trip_id: tripId,
                notification_date: date,
                notification_type: type.rawValue,
                reason: type == .gpsAbsence ? nil : reason,
                custom_message: customMessage
            )
        )
    }

    static func deleteNotification(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "admin_trip_notifications",
            query: ["id": "eq.\(id)"]
        )
    }

    static func replaceNotification(
        existingId: String,
        networkId: String,
        tripId: String,
        date: String,
        type: TripAdminNotificationType,
        reason: String?,
        customMessage: String?
    ) async throws {
        try await deleteNotification(id: existingId)
        try await createNotification(
            networkId: networkId,
            tripId: tripId,
            date: date,
            type: type,
            reason: reason,
            customMessage: customMessage
        )
    }

    static func previewNotificationMessage(
        type: TripAdminNotificationType,
        reason: String,
        stopName: String,
        departureTime: String,
        directionName: String?,
        customMessage: String
    ) -> String {
        switch type {
        case .gpsAbsence:
            if !customMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return customMessage
            }
            return "Ce bus ne sera pas géolocalisé, suite à un problème technique, nous sommes désolé pour la gêne occasionée."
        case .riskDelay, .riskCancellation:
            let riskText = type == .riskDelay ? "risque d'être retardé" : "risque d'être supprimé"
            let article = feminineArticle(for: reason) ? "une" : "un"
            let destination = directionName.map { " à destination de \($0)" } ?? ""
            return """
            Suite à \(article) \(reason), le départ de \(stopName) à \(departureTime)\(destination) \(riskText) d'après nos informations.

            Merci de prendre vos précautions et restez attentif via l'application BUS CONNECT.
            """
        }
    }

    private static func feminineArticle(for reason: String) -> Bool {
        let feminine = ["Panne de bus", "Circulation difficile", "Absence conducteur", "Correspondance TER", "Manifestation"]
        let lower = reason.lowercased()
        return feminine.contains { lower.contains($0.lowercased()) }
    }
}
