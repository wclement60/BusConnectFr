import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Modèles

enum MouvementSocialStatus: String, CaseIterable, Identifiable, Codable {
    case enAttente = "en_attente"
    case aucunePerturbation = "aucune_perturbation"
    case perturbations = "perturbations"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .enAttente: return "En attente"
        case .aucunePerturbation: return "Aucune perturbation"
        case .perturbations: return "Perturbations"
        }
    }

    var color: Color {
        switch self {
        case .enAttente: return .yellow
        case .aucunePerturbation: return .green
        case .perturbations: return .red
        }
    }

    var icon: String {
        switch self {
        case .enAttente: return "clock.fill"
        case .aucunePerturbation: return "checkmark.circle.fill"
        case .perturbations: return "exclamationmark.triangle.fill"
        }
    }
}

enum MouvementSocialEventStatus: String, CaseIterable, Identifiable {
    case active, draft, archived

    var id: String { rawValue }

    var label: String {
        switch self {
        case .active: return "Actif"
        case .draft: return "Brouillon"
        case .archived: return "Archivé"
        }
    }

    var color: Color {
        switch self {
        case .active: return .green
        case .draft: return .gray
        case .archived: return .orange
        }
    }
}

struct MouvementSocialEvent: Decodable, Identifiable, Hashable {
    let id: String
    let slug: String
    let pageTitle: String
    let pageDate: String
    let messageTitle: String?
    let messageContent: String?
    let status: String
    let displayOrder: Int?
    let navbarGradientFrom: String?
    let navbarGradientTo: String?
    let navbarGradientDarkFrom: String?
    let navbarGradientDarkTo: String?
    let navbarTitle: String?
    let navbarContent: String?
    let updatedAt: Date?
}

struct MouvementSocialRow: Decodable {
    let id: Int
    let networkId: String
    let status: String
    let message: String?
    let eventId: String?
    let updatedAt: Date?
}

struct MSNetworkRow: Decodable {
    let networkId: String
    let networkName: String
    let region: String?
}

struct MSAgencyRow: Decodable {
    let networkId: String
    let agencyName: String?
}

struct MouvementSocialEntry: Equatable, Hashable {
    var id: Int?
    var status: MouvementSocialStatus
    var message: String
}

struct MSNetworkItem: Identifiable, Hashable {
    let networkId: String
    let networkName: String
    let region: String
    let agencyName: String
    var entry: MouvementSocialEntry

    var id: String { networkId }
}

struct GlobalMessage: Decodable, Identifiable {
    let id: String
    let messageKey: String
    let title: String
    let content: String
    let pageTitle: String?
    let pageDate: String?
    let updatedAt: Date?
}

struct GlobalMessageForm: Equatable {
    var title = ""
    var content = ""
    var pageTitle = "Mouvement Social"
    var pageDate = ""
}

struct CreateMouvementSocialEventForm: Equatable {
    var slug = ""
    var pageDate = ""
    var pageTitle = "Mouvement Social"
    var messageTitle = "Mouvement social national"
    var messageContent = "Un mouvement social national perturbera vos réseaux de bus. Nous vous tiendrons informés des perturbations en temps réel."
    var status = "active"
}

struct MouvementSocialEventForm: Equatable {
    var slug = ""
    var pageTitle = "Mouvement Social"
    var pageDate = ""
    var messageTitle = "Mouvement social national"
    var messageContent = ""
    var status = "draft"
    var displayOrder = 0
    var navbarGradientFrom = "orange-500"
    var navbarGradientTo = "red-600"
    var navbarGradientDarkFrom = "orange-600"
    var navbarGradientDarkTo = "red-700"
    var navbarTitle = ""
    var navbarContent = ""

    init() {}

    init(event: MouvementSocialEvent) {
        slug = event.slug
        pageTitle = event.pageTitle
        pageDate = event.pageDate
        messageTitle = event.messageTitle ?? "Mouvement social national"
        messageContent = event.messageContent ?? ""
        status = event.status
        displayOrder = event.displayOrder ?? 0
        navbarGradientFrom = event.navbarGradientFrom ?? "orange-500"
        navbarGradientTo = event.navbarGradientTo ?? "red-600"
        navbarGradientDarkFrom = event.navbarGradientDarkFrom ?? "orange-600"
        navbarGradientDarkTo = event.navbarGradientDarkTo ?? "red-700"
        navbarTitle = event.navbarTitle ?? ""
        navbarContent = event.navbarContent ?? ""
    }

    var isValid: Bool {
        !slug.isEmpty
            && slug.count == 4 && slug.allSatisfy(\.isNumber)
            && !pageDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !messageContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !navbarTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !navbarContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct MouvementSocialStats {
    var total = 0
    var enAttente = 0
    var aucunePerturbation = 0
    var perturbations = 0
}

struct MouvementSocialAttachment: Decodable, Identifiable {
    let id: Int
    let mouvementSocialId: Int
    let fileName: String
    let fileUrl: String
    let fileType: String?
    let fileSize: Int?
    let mimeType: String?

    var resolvedMimeType: String { mimeType ?? "application/octet-stream" }
    var resolvedFileSize: Int { fileSize ?? 0 }
}

// MARK: - Payloads

private struct CreateEventPayload: Encodable {
    let slug: String
    let pageTitle: String
    let pageDate: String
    let messageTitle: String
    let messageContent: String
    let status: String
    let displayOrder: Int
    let navbarGradientFrom: String
    let navbarGradientTo: String
    let navbarGradientDarkFrom: String
    let navbarGradientDarkTo: String
    let navbarTitle: String
    let navbarContent: String

    enum CodingKeys: String, CodingKey {
        case slug, status
        case pageTitle = "page_title"
        case pageDate = "page_date"
        case messageTitle = "message_title"
        case messageContent = "message_content"
        case displayOrder = "display_order"
        case navbarGradientFrom = "navbar_gradient_from"
        case navbarGradientTo = "navbar_gradient_to"
        case navbarGradientDarkFrom = "navbar_gradient_dark_from"
        case navbarGradientDarkTo = "navbar_gradient_dark_to"
        case navbarTitle = "navbar_title"
        case navbarContent = "navbar_content"
    }
}

private struct UpdateEventPayload: Encodable {
    let slug: String
    let pageTitle: String
    let pageDate: String
    let messageTitle: String
    let messageContent: String
    let status: String
    let displayOrder: Int
    let navbarGradientFrom: String
    let navbarGradientTo: String
    let navbarGradientDarkFrom: String
    let navbarGradientDarkTo: String
    let navbarTitle: String
    let navbarContent: String

    enum CodingKeys: String, CodingKey {
        case slug, status
        case pageTitle = "page_title"
        case pageDate = "page_date"
        case messageTitle = "message_title"
        case messageContent = "message_content"
        case displayOrder = "display_order"
        case navbarGradientFrom = "navbar_gradient_from"
        case navbarGradientTo = "navbar_gradient_to"
        case navbarGradientDarkFrom = "navbar_gradient_dark_from"
        case navbarGradientDarkTo = "navbar_gradient_dark_to"
        case navbarTitle = "navbar_title"
        case navbarContent = "navbar_content"
    }
}

private struct EventStatusPatch: Encodable {
    let status: String
}

private struct MouvementSocialEventIdPatch: Encodable {
    let eventId: String

    enum CodingKeys: String, CodingKey {
        case eventId = "event_id"
    }
}

private struct MouvementSocialUpsertPayload: Encodable {
    let networkId: String
    let status: String
    let message: String?
    let eventId: String?
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case status, message
        case networkId = "network_id"
        case eventId = "event_id"
        case updatedAt = "updated_at"
    }
}

private struct GlobalMessageUpdatePayload: Encodable {
    let title: String
    let content: String
    let pageTitle: String
    let pageDate: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case title, content
        case pageTitle = "page_title"
        case pageDate = "page_date"
        case updatedAt = "updated_at"
    }
}

private struct AttachmentInsertPayload: Encodable {
    let mouvementSocialId: Int
    let fileName: String
    let fileUrl: String
    let fileType: String
    let fileSize: Int
    let mimeType: String
    let uploadedBy: String?

    enum CodingKeys: String, CodingKey {
        case fileName = "file_name"
        case fileUrl = "file_url"
        case fileType = "file_type"
        case fileSize = "file_size"
        case mimeType = "mime_type"
        case uploadedBy = "uploaded_by"
        case mouvementSocialId = "mouvement_social_id"
    }
}

// MARK: - Helpers

enum MouvementSocialFormatting {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        return formatter.string(from: value)
    }

    static func fileSize(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.1f Ko", kb) }
        return String(format: "%.1f Mo", kb / 1024)
    }

    static func publicPageURL(slug: String) -> URL? {
        URL(string: "https://bus-connect.fr/#/ms/\(slug)")
    }

    static func shareMessage(for event: MouvementSocialEvent) -> String {
        var parts: [String] = []

        if let title = event.messageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            parts.append(title)
        }

        parts.append("\(event.pageTitle) - \(event.pageDate)")

        if let content = event.messageContent?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty {
            parts.append(content)
        }

        parts.append("Suivez l'état de tous les réseaux en temps réel dans l'application Bus Connect.")
        parts.append("Téléchargez Bus Connect sur iOS :\n\(AppVersion.appStoreURL.absoluteString)")
        return parts.joined(separator: "\n\n")
    }
}

enum MouvementSocialNavbarColors {
    static let lightFrom = ["orange-500", "red-500", "blue-500", "green-500", "purple-500", "yellow-500", "pink-500", "indigo-500"]
    static let lightTo = ["red-600", "orange-600", "blue-600", "green-600", "purple-600", "yellow-600", "pink-600", "indigo-600"]
    static let darkFrom = ["orange-600", "red-600", "blue-600", "green-600", "purple-600", "yellow-600", "pink-600", "indigo-600"]
    static let darkTo = ["red-700", "orange-700", "blue-700", "green-700", "purple-700", "yellow-700", "pink-700", "indigo-700"]

    static func color(_ name: String) -> Color {
        switch name {
        case "orange-500": return Color(red: 0.976, green: 0.451, blue: 0.086)
        case "orange-600": return Color(red: 0.918, green: 0.345, blue: 0.047)
        case "orange-700": return Color(red: 0.761, green: 0.255, blue: 0.047)
        case "red-500": return Color(red: 0.937, green: 0.267, blue: 0.267)
        case "red-600": return Color(red: 0.863, green: 0.149, blue: 0.149)
        case "red-700": return Color(red: 0.725, green: 0.110, blue: 0.110)
        case "blue-500": return Color(red: 0.231, green: 0.510, blue: 0.965)
        case "blue-600": return Color(red: 0.145, green: 0.388, blue: 0.922)
        case "blue-700": return Color(red: 0.114, green: 0.306, blue: 0.847)
        case "green-500": return Color(red: 0.133, green: 0.773, blue: 0.369)
        case "green-600": return Color(red: 0.086, green: 0.639, blue: 0.290)
        case "green-700": return Color(red: 0.082, green: 0.502, blue: 0.239)
        case "purple-500": return Color(red: 0.659, green: 0.333, blue: 0.969)
        case "purple-600": return Color(red: 0.576, green: 0.200, blue: 0.918)
        case "purple-700": return Color(red: 0.486, green: 0.227, blue: 0.929)
        case "yellow-500": return Color(red: 0.918, green: 0.702, blue: 0.031)
        case "yellow-600": return Color(red: 0.792, green: 0.541, blue: 0.027)
        case "yellow-700": return Color(red: 0.631, green: 0.384, blue: 0.027)
        case "pink-500": return Color(red: 0.925, green: 0.282, blue: 0.600)
        case "pink-600": return Color(red: 0.859, green: 0.153, blue: 0.467)
        case "pink-700": return Color(red: 0.745, green: 0.094, blue: 0.365)
        case "indigo-500": return Color(red: 0.388, green: 0.400, blue: 0.945)
        case "indigo-600": return Color(red: 0.306, green: 0.275, blue: 0.898)
        case "indigo-700": return Color(red: 0.263, green: 0.220, blue: 0.792)
        default: return .orange
        }
    }
}

enum MouvementSocialAttachmentRules {
    static let maxFileSize = 10 * 1024 * 1024

    static let importerContentTypes: [UTType] = {
        var types: [UTType] = [.pdf, .png, .jpeg, .gif, .plainText]
        if let webp = UTType(filenameExtension: "webp") { types.append(webp) }
        for ext in ["doc", "docx", "xls", "xlsx", "txt"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }()

    static func category(for mimeType: String) -> String {
        if mimeType.hasPrefix("image/") { return "image" }
        if mimeType == "application/pdf" { return "document" }
        return "document"
    }

    static func icon(for mimeType: String) -> String {
        if mimeType.hasPrefix("image/") { return "photo" }
        if mimeType == "application/pdf" { return "doc.fill" }
        return "paperclip"
    }

    static func isPDF(_ attachment: MouvementSocialAttachment) -> Bool {
        let mime = attachment.resolvedMimeType.lowercased()
        let type = attachment.fileType?.lowercased() ?? ""
        let name = attachment.fileName.lowercased()
        return mime == "application/pdf"
            || mime.contains("pdf")
            || type == "pdf"
            || type == "document"
            || name.hasSuffix(".pdf")
    }

    static func resolvedURL(for rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil {
            return url
        }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(string: encoded)
        }
        return nil
    }

    static func mimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension),
           let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    /// Lit un fichier choisi via `fileImporter` (accès sécurisé iOS).
    static func readImportedFile(from url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var readError: Error?
        var data: Data?

        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readableURL in
            do {
                // Copie vers un fichier temporaire : plus fiable (iCloud, Fichiers, etc.)
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + "_" + readableURL.lastPathComponent)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try FileManager.default.removeItem(at: tempURL)
                }
                try FileManager.default.copyItem(at: readableURL, to: tempURL)
                data = try Data(contentsOf: tempURL)
            } catch {
                readError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let readError { throw readError }
        guard let data else {
            throw CocoaError(.fileNoSuchFile)
        }
        return data
    }
}

// MARK: - API

enum AdminMouvementSocialAPI {
    private static let eventSelect = """
    id,slug,page_title,page_date,message_title,message_content,status,display_order,\
    navbar_gradient_from,navbar_gradient_to,navbar_gradient_dark_from,navbar_gradient_dark_to,\
    navbar_title,navbar_content,updated_at
    """

    static func loadEvents() async throws -> [MouvementSocialEvent] {
        try await SupabaseService.shared.fetch(
            from: "mouvement_social_events",
            select: eventSelect,
            order: "display_order.asc"
        )
    }

    private static func payload(from form: MouvementSocialEventForm) -> CreateEventPayload {
        CreateEventPayload(
            slug: form.slug.trimmingCharacters(in: .whitespacesAndNewlines),
            pageTitle: form.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            pageDate: form.pageDate.trimmingCharacters(in: .whitespacesAndNewlines),
            messageTitle: form.messageTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            messageContent: form.messageContent.trimmingCharacters(in: .whitespacesAndNewlines),
            status: form.status,
            displayOrder: form.displayOrder,
            navbarGradientFrom: form.navbarGradientFrom,
            navbarGradientTo: form.navbarGradientTo,
            navbarGradientDarkFrom: form.navbarGradientDarkFrom,
            navbarGradientDarkTo: form.navbarGradientDarkTo,
            navbarTitle: form.navbarTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            navbarContent: form.navbarContent.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    static func createEvent(form: CreateMouvementSocialEventForm) async throws -> MouvementSocialEvent {
        var eventForm = MouvementSocialEventForm()
        eventForm.slug = form.slug
        eventForm.pageTitle = form.pageTitle
        eventForm.pageDate = form.pageDate
        eventForm.messageTitle = form.messageTitle
        eventForm.messageContent = form.messageContent
        eventForm.status = form.status
        eventForm.navbarTitle = form.pageDate
        eventForm.navbarContent = form.messageTitle
        return try await createFullEvent(form: eventForm)
    }

    static func createFullEvent(form: MouvementSocialEventForm) async throws -> MouvementSocialEvent {
        try await SupabaseService.shared.insertReturning(
            into: "mouvement_social_events",
            values: payload(from: form)
        )
    }

    static func updateEvent(id: String, form: MouvementSocialEventForm) async throws {
        let payload = UpdateEventPayload(
            slug: form.slug.trimmingCharacters(in: .whitespacesAndNewlines),
            pageTitle: form.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            pageDate: form.pageDate.trimmingCharacters(in: .whitespacesAndNewlines),
            messageTitle: form.messageTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            messageContent: form.messageContent.trimmingCharacters(in: .whitespacesAndNewlines),
            status: form.status,
            displayOrder: form.displayOrder,
            navbarGradientFrom: form.navbarGradientFrom,
            navbarGradientTo: form.navbarGradientTo,
            navbarGradientDarkFrom: form.navbarGradientDarkFrom,
            navbarGradientDarkTo: form.navbarGradientDarkTo,
            navbarTitle: form.navbarTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            navbarContent: form.navbarContent.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        try await SupabaseService.shared.update(
            from: "mouvement_social_events",
            query: ["id": "eq.\(id)"],
            values: payload
        )
    }

    static func deleteEvent(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "mouvement_social_events",
            query: ["id": "eq.\(id)"]
        )
    }

    static func updateEventStatus(id: String, status: String) async throws {
        try await SupabaseService.shared.update(
            from: "mouvement_social_events",
            query: ["id": "eq.\(id)"],
            values: EventStatusPatch(status: status)
        )
    }

    static func loadGlobalMessage() async throws -> GlobalMessage? {
        let rows: [GlobalMessage] = try await SupabaseService.shared.fetch(
            from: "global_messages",
            query: [
                "message_key": "eq.mouvement_social_main",
                "is_active": "eq.true"
            ],
            select: "id,message_key,title,content,page_title,page_date,updated_at",
            limit: 1
        )
        return rows.first
    }

    static func updateGlobalMessage(id: String, form: GlobalMessageForm) async throws -> GlobalMessage {
        let payload = GlobalMessageUpdatePayload(
            title: form.title.trimmingCharacters(in: .whitespacesAndNewlines),
            content: form.content.trimmingCharacters(in: .whitespacesAndNewlines),
            pageTitle: form.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            pageDate: form.pageDate.trimmingCharacters(in: .whitespacesAndNewlines),
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )
        try await SupabaseService.shared.update(
            from: "global_messages",
            query: ["id": "eq.\(id)"],
            values: payload
        )
        let rows: [GlobalMessage] = try await SupabaseService.shared.fetch(
            from: "global_messages",
            query: ["id": "eq.\(id)"],
            select: "id,message_key,title,content,page_title,page_date,updated_at",
            limit: 1
        )
        guard let updated = rows.first else {
            throw SupabaseError.decodingError("Message global introuvable après mise à jour")
        }
        return updated
    }

    static func loadNetworks(eventId: String?) async throws -> [MSNetworkItem] {
        async let networksTask: [BusNetwork] = SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region,logo_url",
            order: "region.asc,network_name.asc"
        )
        async let agenciesTask: [MSAgencyRow] = SupabaseService.shared.fetch(
            from: "agency",
            select: "network_id,agency_name"
        )

        var msQuery: [String: String] = [:]
        if let eventId {
            msQuery["event_id"] = "eq.\(eventId)"
        }

        async let msTask: [MouvementSocialRow] = SupabaseService.shared.fetch(
            from: "mouvement_social",
            query: msQuery,
            select: "id,network_id,status,message,event_id,updated_at"
        )

        let loadedNetworks = try await networksTask
        // Only persisted networks are editable: adding a local-only option could
        // offer writes whose network foreign key does not exist yet.
        let networks = loadedNetworks.map { network in
            IDFMTransportSource.matches(network.networkId)
                ? IDFMTransportSource.configuredNetwork(from: network) : network
        }
        RemoteLogoRegistry.register(networks: networks)
        let agencies = try await agenciesTask
        let msRows = try await msTask
        let msByNetwork = Dictionary(uniqueKeysWithValues: msRows.map { ($0.networkId, $0) })

        return networks.map { network in
            let agency = agencies.first { $0.networkId == network.networkId }
            let ms = msByNetwork[network.networkId]
            let status = MouvementSocialStatus(rawValue: ms?.status ?? "") ?? .enAttente
            let message = ms?.message ?? "Informations en cours de mise à jour - Détails communiqués 48h avant"
            return MSNetworkItem(
                networkId: network.networkId,
                networkName: network.networkName,
                region: network.region ?? "Autres",
                agencyName: agency?.agencyName ?? (IDFMTransportSource.matches(network.networkId)
                    ? network.agencyName : "Agence non spécifiée"),
                entry: MouvementSocialEntry(id: ms?.id, status: status, message: message)
            )
        }
    }

    static func updateNetwork(
        networkId: String,
        status: MouvementSocialStatus,
        message: String,
        eventId: String
    ) async throws -> MouvementSocialEntry {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = MouvementSocialUpsertPayload(
            networkId: networkId,
            status: status.rawValue,
            message: trimmedMessage.nilIfEmpty,
            eventId: eventId,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )

        let existing: [MouvementSocialRow] = try await SupabaseService.shared.fetch(
            from: "mouvement_social",
            query: [
                "network_id": "eq.\(networkId)",
                "event_id": "eq.\(eventId)"
            ],
            select: "id",
            limit: 1
        )

        if let row = existing.first {
            try await SupabaseService.shared.update(
                from: "mouvement_social",
                query: ["id": "eq.\(row.id)"],
                values: payload
            )
            return MouvementSocialEntry(id: row.id, status: status, message: trimmedMessage)
        }

        try await SupabaseService.shared.insert(into: "mouvement_social", values: payload)
        let inserted: [MouvementSocialRow] = try await SupabaseService.shared.fetch(
            from: "mouvement_social",
            query: [
                "network_id": "eq.\(networkId)",
                "event_id": "eq.\(eventId)"
            ],
            select: "id,status,message",
            limit: 1
        )
        guard let created = inserted.first else {
            throw SupabaseError.decodingError("Impossible de créer le statut mouvement social")
        }
        return MouvementSocialEntry(
            id: created.id,
            status: MouvementSocialStatus(rawValue: created.status) ?? status,
            message: created.message ?? trimmedMessage
        )
    }

    static func ensureMouvementSocial(networkId: String, eventId: String) async throws -> Int {
        let exact: [MouvementSocialRow] = try await SupabaseService.shared.fetch(
            from: "mouvement_social",
            query: [
                "network_id": "eq.\(networkId)",
                "event_id": "eq.\(eventId)"
            ],
            select: "id",
            limit: 1
        )
        if let row = exact.first { return row.id }

        // Compatibilité : ancienne contrainte UNIQUE(network_id) sans event_id
        let byNetwork: [MouvementSocialRow] = try await SupabaseService.shared.fetch(
            from: "mouvement_social",
            query: ["network_id": "eq.\(networkId)"],
            select: "id,event_id",
            limit: 1
        )
        if let row = byNetwork.first {
            if row.eventId != eventId {
                try await SupabaseService.shared.update(
                    from: "mouvement_social",
                    query: ["id": "eq.\(row.id)"],
                    values: MouvementSocialEventIdPatch(eventId: eventId)
                )
            }
            return row.id
        }

        let entry = try await updateNetwork(
            networkId: networkId,
            status: .enAttente,
            message: "",
            eventId: eventId
        )
        guard let id = entry.id else {
            throw SupabaseError.decodingError("Impossible d'initialiser le mouvement social")
        }
        return id
    }

    static func loadAttachments(mouvementSocialId: Int) async throws -> [MouvementSocialAttachment] {
        try await SupabaseService.shared.fetch(
            from: "mouvement_social_attachments",
            query: ["mouvement_social_id": "eq.\(mouvementSocialId)"],
            select: "id,mouvement_social_id,file_name,file_url,file_type,file_size,mime_type",
            order: "created_at.desc"
        )
    }

    static func uploadAttachment(
        mouvementSocialId: Int,
        fileName: String,
        data: Data,
        mimeType: String,
        uploadedBy: String?
    ) async throws {
        let category = MouvementSocialAttachmentRules.category(for: mimeType)
        let fileURL = try await SupabaseService.shared.uploadMouvementSocialFile(
            mouvementSocialId: mouvementSocialId,
            fileName: fileName,
            data: data,
            mimeType: mimeType
        )
        try await SupabaseService.shared.insert(
            into: "mouvement_social_attachments",
            values: AttachmentInsertPayload(
                mouvementSocialId: mouvementSocialId,
                fileName: fileName,
                fileUrl: fileURL,
                fileType: category,
                fileSize: data.count,
                mimeType: mimeType,
                uploadedBy: uploadedBy
            )
        )
    }

    static func deleteAttachment(id: Int) async throws {
        try await SupabaseService.shared.delete(
            from: "mouvement_social_attachments",
            query: ["id": "eq.\(id)"]
        )
    }

    static func computeStats(from networks: [MSNetworkItem]) -> MouvementSocialStats {
        var stats = MouvementSocialStats()
        stats.total = networks.count
        for network in networks {
            switch network.entry.status {
            case .enAttente: stats.enAttente += 1
            case .aucunePerturbation: stats.aucunePerturbation += 1
            case .perturbations: stats.perturbations += 1
            }
        }
        return stats
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
