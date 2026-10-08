import Foundation
import SwiftUI

// MARK: - Modèles

struct GtfsConfigNetwork: Decodable {
    let networkId: String
    let networkName: String
    let region: String?
}

struct GtfsAutoUpdateConfig: Decodable, Identifiable {
    let id: String
    let networkId: String
    let gtfsUrl: String
    let sourceName: String?
    let sourceInfoUrl: String?
    let updateFrequency: String
    let isEnabled: Bool
    let preferredUpdateHour: Int?
    let preferredUpdateMinute: Int?
    let preferredUpdateDay: Int?
    let lastUpdateStatus: String?
    let lastUpdateAt: Date?
    let lastSuccessfulUpdateAt: Date?
    let lastErrorMessage: String?
    let totalUpdates: Int?
    let successfulUpdates: Int?
    let failedUpdates: Int?
    let deleteOldData: Bool?
    let autoGenerateCities: Bool?
    let notifyOnError: Bool?
    let tablesToUpdate: [String]?
    let networks: GtfsConfigNetwork?

    var networkName: String { networks?.networkName ?? networkId }
    var region: String { networks?.region ?? "Autres" }
    var status: String { lastUpdateStatus ?? "pending" }
    var updatesAllTables: Bool { tablesToUpdate == nil || tablesToUpdate?.isEmpty == true }
}

struct GtfsUpdateHistoryEntry: Decodable, Identifiable {
    let id: String
    let configId: String
    let networkId: String
    let startedAt: Date?
    let completedAt: Date?
    let status: String
    let errorMessage: String?
    let durationSeconds: Int?
    let gtfsFileSizeBytes: Int64?
    let gtfsUrl: String?
}

struct GtfsEdgeFunctionResponse: Decodable {
    let message: String?
    let error: String?
    let results: [GtfsEdgeFunctionResult]?
}

struct GtfsEdgeFunctionResult: Decodable {
    let networkId: String?
    let networkName: String?
    let success: Bool?
    let error: String?
}

// MARK: - Formulaire

struct GtfsAutoUpdateForm: Equatable {
    var networkId = ""
    var gtfsUrl = ""
    var sourceName = ""
    var sourceInfoUrl = ""
    var updateFrequency = "daily"
    var isEnabled = true
    var preferredUpdateHour = 3
    var preferredUpdateMinute = 0
    var preferredUpdateDay = 1
    var deleteOldData = true
    var autoGenerateCities = false
    var notifyOnError = true
    var updateAllTables = true
    var selectedTables: Set<String> = []

    init() {}

    init(config: GtfsAutoUpdateConfig) {
        networkId = config.networkId
        gtfsUrl = config.gtfsUrl
        sourceName = config.sourceName ?? ""
        sourceInfoUrl = config.sourceInfoUrl ?? ""
        updateFrequency = config.updateFrequency
        isEnabled = config.isEnabled
        preferredUpdateHour = config.preferredUpdateHour ?? 3
        preferredUpdateMinute = config.preferredUpdateMinute ?? 0
        preferredUpdateDay = config.preferredUpdateDay ?? 1
        deleteOldData = config.deleteOldData ?? true
        autoGenerateCities = config.autoGenerateCities ?? false
        notifyOnError = config.notifyOnError ?? true
        if config.updatesAllTables {
            updateAllTables = true
            selectedTables = []
        } else {
            updateAllTables = false
            selectedTables = Set(config.tablesToUpdate ?? [])
        }
    }

    var isValid: Bool {
        !networkId.isEmpty && gtfsUrl.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("http")
    }
}

enum GtfsUpdateFrequency: String, CaseIterable, Identifiable {
    case hourly, daily, weekly, monthly, manual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hourly: return "Toutes les heures"
        case .daily: return "Quotidienne"
        case .weekly: return "Hebdomadaire"
        case .monthly: return "Mensuelle"
        case .manual: return "Manuelle"
        }
    }
}

enum GtfsUpdateStatus: String {
    case pending, success, error, running

    var label: String {
        switch self {
        case .pending: return "En attente"
        case .success: return "Succès"
        case .error: return "Erreur"
        case .running: return "En cours"
        }
    }

    var color: Color {
        switch self {
        case .pending: return .secondary
        case .success: return .green
        case .error: return .red
        case .running: return .blue
        }
    }
}

enum GtfsSelectableTable: String, CaseIterable, Identifiable {
    case agency, stops, routes, calendar, calendarDates = "calendar_dates"
    case shapes, trips, stopTimes = "stop_times", transfers

    var id: String { rawValue }

    var label: String {
        switch self {
        case .agency: return "Agency"
        case .stops: return "Stops"
        case .routes: return "Routes"
        case .calendar: return "Calendar"
        case .calendarDates: return "Calendar Dates"
        case .shapes: return "Shapes"
        case .trips: return "Trips"
        case .stopTimes: return "Stop Times"
        case .transfers: return "Transfers"
        }
    }
}

enum GtfsWeekday: Int, CaseIterable, Identifiable {
    case sunday = 0, monday, tuesday, wednesday, thursday, friday, saturday

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .sunday: return "Dimanche"
        case .monday: return "Lundi"
        case .tuesday: return "Mardi"
        case .wednesday: return "Mercredi"
        case .thursday: return "Jeudi"
        case .friday: return "Vendredi"
        case .saturday: return "Samedi"
        }
    }
}

// MARK: - Payloads REST

private struct GtfsConfigInsertPayload: Encodable {
    let networkId: String
    let gtfsUrl: String
    let sourceName: String?
    let sourceInfoUrl: String?
    let updateFrequency: String
    let isEnabled: Bool
    let preferredUpdateHour: Int
    let preferredUpdateMinute: Int
    let preferredUpdateDay: Int
    let deleteOldData: Bool
    let autoGenerateCities: Bool
    let notifyOnError: Bool
    let tablesToUpdate: [String]?
    let createdBy: String?

    enum CodingKeys: String, CodingKey {
        case networkId = "network_id"
        case gtfsUrl = "gtfs_url"
        case sourceName = "source_name"
        case sourceInfoUrl = "source_info_url"
        case updateFrequency = "update_frequency"
        case isEnabled = "is_enabled"
        case preferredUpdateHour = "preferred_update_hour"
        case preferredUpdateMinute = "preferred_update_minute"
        case preferredUpdateDay = "preferred_update_day"
        case deleteOldData = "delete_old_data"
        case autoGenerateCities = "auto_generate_cities"
        case notifyOnError = "notify_on_error"
        case tablesToUpdate = "tables_to_update"
        case createdBy = "created_by"
    }
}

private struct GtfsConfigUpdatePayload: Encodable {
    let gtfsUrl: String
    let sourceName: String?
    let sourceInfoUrl: String?
    let updateFrequency: String
    let isEnabled: Bool
    let preferredUpdateHour: Int
    let preferredUpdateMinute: Int
    let preferredUpdateDay: Int
    let deleteOldData: Bool
    let autoGenerateCities: Bool
    let notifyOnError: Bool
    let tablesToUpdate: [String]?

    enum CodingKeys: String, CodingKey {
        case gtfsUrl = "gtfs_url"
        case sourceName = "source_name"
        case sourceInfoUrl = "source_info_url"
        case updateFrequency = "update_frequency"
        case isEnabled = "is_enabled"
        case preferredUpdateHour = "preferred_update_hour"
        case preferredUpdateMinute = "preferred_update_minute"
        case preferredUpdateDay = "preferred_update_day"
        case deleteOldData = "delete_old_data"
        case autoGenerateCities = "auto_generate_cities"
        case notifyOnError = "notify_on_error"
        case tablesToUpdate = "tables_to_update"
    }
}

private struct GtfsEnabledPatch: Encodable {
    let isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
    }
}

private struct GtfsForceStopConfigPatch: Encodable {
    let lastUpdateStatus: String
    let lastErrorMessage: String

    enum CodingKeys: String, CodingKey {
        case lastUpdateStatus = "last_update_status"
        case lastErrorMessage = "last_error_message"
    }
}

private struct GtfsForceStopHistoryPatch: Encodable {
    let status: String
    let errorMessage: String
    let completedAt: String

    enum CodingKeys: String, CodingKey {
        case status
        case errorMessage = "error_message"
        case completedAt = "completed_at"
    }
}

private struct GtfsScheduleBackup {
    let frequency: String
    let hour: Int
    let minute: Int
    let day: Int
}

private struct GtfsTriggerSchedulePatch: Encodable {
    let updateFrequency: String
    let preferredUpdateHour: Int
    let preferredUpdateMinute: Int
    let lastUpdateAt: String

    enum CodingKeys: String, CodingKey {
        case updateFrequency = "update_frequency"
        case preferredUpdateHour = "preferred_update_hour"
        case preferredUpdateMinute = "preferred_update_minute"
        case lastUpdateAt = "last_update_at"
    }
}

private struct GtfsScheduleRestorePatch: Encodable {
    let updateFrequency: String
    let preferredUpdateHour: Int
    let preferredUpdateMinute: Int
    let preferredUpdateDay: Int

    enum CodingKeys: String, CodingKey {
        case updateFrequency = "update_frequency"
        case preferredUpdateHour = "preferred_update_hour"
        case preferredUpdateMinute = "preferred_update_minute"
        case preferredUpdateDay = "preferred_update_day"
    }
}

// MARK: - Helpers

enum GtfsAutoUpdateFormatting {
    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func date(_ value: Date?) -> String {
        guard let value else { return "Jamais" }
        return displayFormatter.string(from: value)
    }

    static func frequencyLabel(_ value: String) -> String {
        GtfsUpdateFrequency(rawValue: value)?.label ?? value
    }

    static func scheduleSummary(for config: GtfsAutoUpdateConfig) -> String {
        if config.updateFrequency == "manual" {
            return "Uniquement sur demande"
        }
        let hour = String(format: "%02d", config.preferredUpdateHour ?? 3)
        let minute = String(format: "%02d", config.preferredUpdateMinute ?? 0)
        var text = "À \(hour):\(minute)"
        if config.updateFrequency == "weekly" || config.updateFrequency == "monthly" {
            let day = GtfsWeekday(rawValue: config.preferredUpdateDay ?? 1)?.label ?? "Lundi"
            text += " le \(day)"
        }
        return text
    }

    static func isUpdateStuck(_ config: GtfsAutoUpdateConfig) -> Bool {
        guard config.status == "running", let started = config.lastUpdateAt else { return false }
        return Date().timeIntervalSince(started) > 600
    }

    static func parisHourMinute() -> (hour: Int, minute: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        let now = Date()
        return (calendar.component(.hour, from: now), calendar.component(.minute, from: now))
    }

    static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

// MARK: - API

enum AdminGtfsAutoUpdateAPI {
    private static let configSelect = """
    id,network_id,gtfs_url,source_name,source_info_url,update_frequency,is_enabled,\
    preferred_update_hour,preferred_update_minute,preferred_update_day,last_update_status,\
    last_update_at,last_successful_update_at,last_error_message,total_updates,successful_updates,\
    failed_updates,delete_old_data,auto_generate_cities,notify_on_error,tables_to_update,\
    networks(network_id,network_name,region)
    """

    static func loadConfigs() async throws -> [GtfsAutoUpdateConfig] {
        try await SupabaseService.shared.fetch(
            from: "gtfs_auto_updates",
            select: configSelect,
            order: "created_at.desc"
        )
    }

    static func loadAvailableNetworks(existingNetworkIds: Set<String>) async throws -> [BusNetwork] {
        let networks: [BusNetwork] = try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_name"
        )
        return networks.filter { !existingNetworkIds.contains($0.networkId) }
    }

    static func loadHistory(configId: String, limit: Int = 20) async throws -> [GtfsUpdateHistoryEntry] {
        try await SupabaseService.shared.fetch(
            from: "gtfs_update_history",
            query: ["config_id": "eq.\(configId)"],
            select: "id,config_id,network_id,started_at,completed_at,status,error_message,duration_seconds,gtfs_file_size_bytes,gtfs_url",
            order: "started_at.desc",
            limit: limit
        )
    }

    static func createConfig(form: GtfsAutoUpdateForm, createdBy: String?) async throws {
        let payload = GtfsConfigInsertPayload(
            networkId: form.networkId,
            gtfsUrl: form.gtfsUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceName: form.sourceName.nilIfEmpty,
            sourceInfoUrl: form.sourceInfoUrl.nilIfEmpty,
            updateFrequency: form.updateFrequency,
            isEnabled: form.isEnabled,
            preferredUpdateHour: form.preferredUpdateHour,
            preferredUpdateMinute: form.preferredUpdateMinute,
            preferredUpdateDay: form.preferredUpdateDay,
            deleteOldData: form.deleteOldData,
            autoGenerateCities: form.autoGenerateCities,
            notifyOnError: form.notifyOnError,
            tablesToUpdate: form.updateAllTables ? nil : Array(form.selectedTables).sorted(),
            createdBy: createdBy
        )
        try await SupabaseService.shared.insert(into: "gtfs_auto_updates", values: payload)
    }

    static func updateConfig(id: String, form: GtfsAutoUpdateForm) async throws {
        let payload = GtfsConfigUpdatePayload(
            gtfsUrl: form.gtfsUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceName: form.sourceName.nilIfEmpty,
            sourceInfoUrl: form.sourceInfoUrl.nilIfEmpty,
            updateFrequency: form.updateFrequency,
            isEnabled: form.isEnabled,
            preferredUpdateHour: form.preferredUpdateHour,
            preferredUpdateMinute: form.preferredUpdateMinute,
            preferredUpdateDay: form.preferredUpdateDay,
            deleteOldData: form.deleteOldData,
            autoGenerateCities: form.autoGenerateCities,
            notifyOnError: form.notifyOnError,
            tablesToUpdate: form.updateAllTables ? nil : Array(form.selectedTables).sorted()
        )
        try await SupabaseService.shared.update(
            from: "gtfs_auto_updates",
            query: ["id": "eq.\(id)"],
            values: payload
        )
    }

    static func deleteConfig(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "gtfs_auto_updates",
            query: ["id": "eq.\(id)"]
        )
    }

    static func toggleConfig(id: String, isEnabled: Bool) async throws {
        try await SupabaseService.shared.update(
            from: "gtfs_auto_updates",
            query: ["id": "eq.\(id)"],
            values: GtfsEnabledPatch(isEnabled: isEnabled)
        )
    }

    static func forceStop(config: GtfsAutoUpdateConfig) async throws {
        try await SupabaseService.shared.update(
            from: "gtfs_auto_updates",
            query: ["id": "eq.\(config.id)"],
            values: GtfsForceStopConfigPatch(
                lastUpdateStatus: "error",
                lastErrorMessage: "Mise à jour forcée à l'arrêt (bloquée depuis trop longtemps)"
            )
        )
        try await SupabaseService.shared.update(
            from: "gtfs_update_history",
            query: [
                "config_id": "eq.\(config.id)",
                "status": "eq.running"
            ],
            values: GtfsForceStopHistoryPatch(
                status: "error",
                errorMessage: "Mise à jour forcée à l'arrêt (bloquée depuis trop longtemps)",
                completedAt: GtfsAutoUpdateFormatting.iso8601(Date())
            )
        )
    }

    /// Lance une MAJ via l'Edge Function serveur (pas d'import GTFS côté app).
    static func triggerManualUpdate(config: GtfsAutoUpdateConfig) async throws -> GtfsEdgeFunctionResponse {
        guard config.status != "running" else {
            throw GtfsAutoUpdateError.updateAlreadyRunning
        }

        let backup = GtfsScheduleBackup(
            frequency: config.updateFrequency,
            hour: config.preferredUpdateHour ?? 3,
            minute: config.preferredUpdateMinute ?? 0,
            day: config.preferredUpdateDay ?? 1
        )

        let (hour, minute) = GtfsAutoUpdateFormatting.parisHourMinute()
        let triggerFrequency = config.updateFrequency == "manual" ? "hourly" : config.updateFrequency
        let staleDate = Date().addingTimeInterval(-7200)

        try await SupabaseService.shared.update(
            from: "gtfs_auto_updates",
            query: ["id": "eq.\(config.id)"],
            values: GtfsTriggerSchedulePatch(
                updateFrequency: triggerFrequency,
                preferredUpdateHour: hour,
                preferredUpdateMinute: minute,
                lastUpdateAt: GtfsAutoUpdateFormatting.iso8601(staleDate)
            )
        )

        defer {
            Task {
                try? await restoreSchedule(configId: config.id, backup: backup)
            }
        }

        let data = try await SupabaseService.shared.invokeEdgeFunction("gtfs-auto-update")
        let response = try JSONDecoder.supabase.decode(GtfsEdgeFunctionResponse.self, from: data)
        if let error = response.error {
            throw GtfsAutoUpdateError.serverError(error)
        }
        return response
    }

    private static func restoreSchedule(configId: String, backup: GtfsScheduleBackup) async throws {
        try await SupabaseService.shared.update(
            from: "gtfs_auto_updates",
            query: ["id": "eq.\(configId)"],
            values: GtfsScheduleRestorePatch(
                updateFrequency: backup.frequency,
                preferredUpdateHour: backup.hour,
                preferredUpdateMinute: backup.minute,
                preferredUpdateDay: backup.day
            )
        )
    }
}

enum GtfsAutoUpdateError: LocalizedError {
    case updateAlreadyRunning
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .updateAlreadyRunning:
            return "Une mise à jour est déjà en cours pour ce réseau."
        case .serverError(let message):
            return message
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
