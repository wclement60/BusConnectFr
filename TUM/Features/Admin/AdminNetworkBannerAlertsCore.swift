import Foundation
import SwiftUI

// MARK: - Modèles

struct NetworkBannerAlert: Decodable, Identifiable, Hashable {
    let id: Int
    let networkId: String?
    let nom: String?
    let message: String?
    let etat: Int?
    let color: String?
    let createdAt: Date?

    var isActive: Bool { (etat ?? 0) == 1 }
    var title: String { nom ?? "Alerte réseau" }
    var bannerColor: Color {
        Color(hex: color ?? "#FBBF24") ?? .yellow
    }
}

struct NetworkBannerAlertStats {
    var total = 0
    var actives = 0
    var inactives = 0
}

struct NetworkBannerAlertComment: Decodable, Identifiable, Hashable {
    let id: Int
    let alertReseauId: Int
    let userId: String
    let body: String
    let authorFirstName: String
    let authorLastInitial: String?
    let authorAvatarUrl: String?
    let createdAt: Date?

    /// « Prénom N. » (initiale du nom).
    var displayName: String {
        let first = authorFirstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let initial = (authorLastInitial ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        if first.isEmpty {
            return "Utilisateur"
        }
        if let letter = initial.first {
            return "\(first) \(letter)."
        }
        return first
    }

    var avatarURL: URL? {
        guard let authorAvatarUrl, !authorAvatarUrl.isEmpty else { return nil }
        if authorAvatarUrl.hasPrefix("http://") || authorAvatarUrl.hasPrefix("https://") {
            return URL(string: authorAvatarUrl)
        }
        return URL(string: Config.supabaseURL + "/storage/v1/object/public/user-avatars/\(authorAvatarUrl)")
    }
}

/// Résumé social pour le carrousel : « Jean D. a réagi », « Jean D. et 2 autres ont réagi ».
struct NetworkBannerReactionSummary: Equatable {
    let count: Int
    let previewNames: [String]
    let previewAvatarURLs: [URL?]

    init(comments: [NetworkBannerAlertComment]) {
        // Uniques par user, plus récents d'abord.
        var seen = Set<String>()
        var unique: [NetworkBannerAlertComment] = []
        for comment in comments.sorted(by: { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }) {
            guard seen.insert(comment.userId).inserted else { continue }
            unique.append(comment)
        }
        count = unique.count
        previewNames = Array(unique.prefix(2).map(\.displayName))
        previewAvatarURLs = Array(unique.prefix(3).map(\.avatarURL))
    }

    var headline: String {
        switch count {
        case 0:
            return "Soyez le premier à réagir"
        case 1:
            return "\(previewNames[0]) a réagi"
        case 2:
            return "\(previewNames[0]) et \(previewNames[1]) ont réagi"
        default:
            let others = count - 1
            return "\(previewNames[0]) et \(others) autres ont réagi"
        }
    }
}

struct NetworkBannerAlertAttachment: Decodable, Identifiable, Hashable {
    let id: Int
    let alertReseauId: Int
    let fileName: String
    let fileUrl: String
    let fileType: String?
    let fileSize: Int?
    let mimeType: String?

    var resolvedMimeType: String { mimeType ?? "application/octet-stream" }
    var resolvedFileSize: Int { fileSize ?? 0 }

    var isPDF: Bool {
        NetworkBannerAttachmentRules.isPDF(
            fileName: fileName,
            mimeType: mimeType,
            fileType: fileType,
            fileURL: NetworkBannerAttachmentRules.resolvedURL(for: fileUrl)
        )
    }

    var isImage: Bool {
        NetworkBannerAttachmentRules.isImage(
            fileName: fileName,
            mimeType: mimeType,
            fileURL: NetworkBannerAttachmentRules.resolvedURL(for: fileUrl)
        )
    }
}

struct NetworkBannerAlertForm: Equatable {
    var networkIds: Set<String> = []
    var nom = ""
    var message = ""
    var etat = 1
    var color = "#FBBF24"

    init() {}

    init(alert: NetworkBannerAlert) {
        if let networkId = alert.networkId {
            networkIds = [networkId]
        }
        nom = alert.nom ?? ""
        message = alert.message ?? ""
        etat = alert.etat ?? 1
        color = alert.color ?? "#FBBF24"
    }

    var isValid: Bool {
        !networkIds.isEmpty
            && !nom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum NetworkBannerColorOption: String, CaseIterable, Identifiable {
    case red = "#EF4444"
    case orange = "#F59E0B"
    case yellow = "#FBBF24"
    case green = "#10B981"
    case blue = "#3B82F6"
    case purple = "#8B5CF6"
    case gray = "#6B7280"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .red: return "Rouge"
        case .orange: return "Orange"
        case .yellow: return "Jaune"
        case .green: return "Vert"
        case .blue: return "Bleu"
        case .purple: return "Violet"
        case .gray: return "Gris"
        }
    }

    var color: Color { Color(hex: rawValue) ?? .gray }
}

enum NetworkBannerStateFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case inactive

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Tous"
        case .active: return "Actives"
        case .inactive: return "Inactives"
        }
    }

    var etatQuery: String? {
        switch self {
        case .all: return nil
        case .active: return "1"
        case .inactive: return "0"
        }
    }
}

// MARK: - Payloads

private struct NetworkBannerInsertPayload: Encodable {
    let networkId: String
    let nom: String
    let message: String
    let etat: Int
    let color: String

    enum CodingKeys: String, CodingKey {
        case networkId = "network_id"
        case nom, message, etat, color
    }
}

private struct NetworkBannerUpdatePayload: Encodable {
    let networkId: String
    let nom: String
    let message: String
    let etat: Int
    let color: String

    enum CodingKeys: String, CodingKey {
        case networkId = "network_id"
        case nom, message, etat, color
    }
}

private struct NetworkBannerEtatPatch: Encodable {
    let etat: Int
}

private struct NetworkBannerAttachmentInsertPayload: Encodable {
    let alertReseauId: Int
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
        case alertReseauId = "alert_reseau_id"
    }
}

private struct NetworkBannerCommentInsertPayload: Encodable {
    let alertReseauId: Int
    let userId: String
    let body: String
    let authorFirstName: String
    let authorLastInitial: String?
    let authorAvatarUrl: String?

    enum CodingKeys: String, CodingKey {
        case alertReseauId = "alert_reseau_id"
        case userId = "user_id"
        case body
        case authorFirstName = "author_first_name"
        case authorLastInitial = "author_last_initial"
        case authorAvatarUrl = "author_avatar_url"
    }
}

// MARK: - Helpers

enum NetworkBannerAttachmentRules {
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif"]

    static func isPDF(fileName: String, mimeType: String?, fileType: String?, fileURL: URL? = nil) -> Bool {
        let mime = (mimeType ?? "").lowercased()
        let type = (fileType ?? "").lowercased()
        let name = fileName.lowercased()
        if mime == "application/pdf" || mime.contains("pdf") { return true }
        if type == "pdf" || type == "document" { return true }
        if name.hasSuffix(".pdf") { return true }
        if let fileURL, fileURL.pathExtension.lowercased() == "pdf" { return true }
        return false
    }

    static func isImage(fileName: String, mimeType: String?, fileURL: URL? = nil) -> Bool {
        if (mimeType ?? "").lowercased().hasPrefix("image/") { return true }
        let nameExt = (fileName as NSString).pathExtension.lowercased()
        if imageExtensions.contains(nameExt) { return true }
        if let fileURL, imageExtensions.contains(fileURL.pathExtension.lowercased()) { return true }
        return false
    }

    static func resolvedURL(for rawValue: String) -> URL? {
        MouvementSocialAttachmentRules.resolvedURL(for: rawValue)
    }
}

enum NetworkBannerAlertFormatting {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static let longDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM yyyy"
        return f
    }()

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        return formatter.string(from: value)
    }

    /// Date longue style blog (BusConnect-RN).
    static func longDate(_ value: Date?) -> String? {
        guard let value else { return nil }
        return longDateFormatter.string(from: value).capitalized
    }

    /// Titre affiché — emojis retirés (aligné `bannerAlertTitle`).
    static func displayTitle(_ nom: String?) -> String {
        let trimmed = stripEmojis(nom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        return trimmed.isEmpty ? "Alerte réseau" : trimmed
    }

    /// Message texte brut sans HTML / emojis (aligné `plainBannerMessage`).
    static func plainMessage(_ message: String?) -> String {
        guard let message else { return "" }
        let withoutHTML = message.replacingOccurrences(
            of: "<[^>]+>",
            with: " ",
            options: .regularExpression
        )
        let collapsed = withoutHTML.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: .regularExpression
        )
        return stripEmojis(collapsed.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func readingTimeLabel(_ message: String?) -> String? {
        let words = plainMessage(message)
            .split(whereSeparator: \.isWhitespace)
            .filter { !$0.isEmpty }
            .count
        guard words > 0 else { return nil }
        let minutes = max(1, Int(ceil(Double(words) / 180.0)))
        return "\(minutes) min de lecture"
    }

    static func messageParagraphs(_ message: String?) -> [String] {
        guard let message else { return [] }
        let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        return cleaned
            .components(separatedBy: "\n\n")
            .map { plainMessage($0) }
            .filter { !$0.isEmpty }
    }

    private static func stripEmojis(_ text: String) -> String {
        text.unicodeScalars
            .filter { scalar in
                !(scalar.properties.isEmoji && scalar.value > 0x238C)
                    && scalar.value != 0xFE0E
                    && scalar.value != 0xFE0F
                    && scalar.value != 0x200D
            }
            .map(String.init)
            .joined()
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - API

enum AdminNetworkBannerAlertsAPI {
    static func loadAlerts(networkId: String?, etat: String?) async throws -> [NetworkBannerAlert] {
        var query: [String: String] = [:]
        if let networkId, !networkId.isEmpty {
            query["network_id"] = "eq.\(networkId)"
        }
        if let etat, !etat.isEmpty {
            query["etat"] = "eq.\(etat)"
        }
        return try await SupabaseService.shared.fetch(
            from: "alert_reseau",
            query: query,
            select: "id,network_id,nom,message,etat,color,created_at",
            order: "created_at.desc"
        )
    }

    static func loadStats() async throws -> NetworkBannerAlertStats {
        let rows: [NetworkBannerAlert] = try await SupabaseService.shared.fetch(
            from: "alert_reseau",
            select: "id,etat"
        )
        let actives = rows.filter { ($0.etat ?? 0) == 1 }.count
        return NetworkBannerAlertStats(
            total: rows.count,
            actives: actives,
            inactives: rows.count - actives
        )
    }

    static func loadNetworks() async throws -> [BusNetwork] {
        try await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name,network_description,region",
            order: "network_name"
        )
    }

    static func createAlerts(form: NetworkBannerAlertForm) async throws {
        let payloadBase = (
            nom: form.nom.trimmingCharacters(in: .whitespacesAndNewlines),
            message: form.message.trimmingCharacters(in: .whitespacesAndNewlines),
            etat: form.etat,
            color: form.color
        )
        for networkId in form.networkIds.sorted() {
            try await SupabaseService.shared.insert(
                into: "alert_reseau",
                values: NetworkBannerInsertPayload(
                    networkId: networkId,
                    nom: payloadBase.nom,
                    message: payloadBase.message,
                    etat: payloadBase.etat,
                    color: payloadBase.color
                )
            )
        }
    }

    static func updateAlert(id: Int, form: NetworkBannerAlertForm) async throws {
        guard let networkId = form.networkIds.first else { return }
        try await SupabaseService.shared.update(
            from: "alert_reseau",
            query: ["id": "eq.\(id)"],
            values: NetworkBannerUpdatePayload(
                networkId: networkId,
                nom: form.nom.trimmingCharacters(in: .whitespacesAndNewlines),
                message: form.message.trimmingCharacters(in: .whitespacesAndNewlines),
                etat: form.etat,
                color: form.color
            )
        )
    }

    static func deleteAlert(id: Int) async throws {
        try await SupabaseService.shared.delete(
            from: "alert_reseau",
            query: ["id": "eq.\(id)"]
        )
    }

    static func toggleEtat(id: Int, currentEtat: Int) async throws {
        let newEtat = currentEtat == 1 ? 0 : 1
        try await SupabaseService.shared.update(
            from: "alert_reseau",
            query: ["id": "eq.\(id)"],
            values: NetworkBannerEtatPatch(etat: newEtat)
        )
    }

    static func loadAttachments(alertReseauId: Int) async throws -> [NetworkBannerAlertAttachment] {
        try await SupabaseService.shared.fetch(
            from: "alert_reseau_attachments",
            query: ["alert_reseau_id": "eq.\(alertReseauId)"],
            select: "id,alert_reseau_id,file_name,file_url,file_type,file_size,mime_type",
            order: "created_at.asc"
        )
    }

    static func uploadAttachment(
        alertReseauId: Int,
        fileName: String,
        data: Data,
        mimeType: String,
        uploadedBy: String?
    ) async throws {
        let category = MouvementSocialAttachmentRules.category(for: mimeType)
        let fileURL = try await SupabaseService.shared.uploadNetworkBannerAlertFile(
            alertReseauId: alertReseauId,
            fileName: fileName,
            data: data,
            mimeType: mimeType
        )
        try await SupabaseService.shared.insert(
            into: "alert_reseau_attachments",
            values: NetworkBannerAttachmentInsertPayload(
                alertReseauId: alertReseauId,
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
            from: "alert_reseau_attachments",
            query: ["id": "eq.\(id)"]
        )
    }
}

// MARK: - Service utilisateur

enum NetworkBannerAlertsService {
    static func loadAttachments(alertReseauId: Int) async throws -> [NetworkBannerAlertAttachment] {
        try await AdminNetworkBannerAlertsAPI.loadAttachments(alertReseauId: alertReseauId)
    }

    static func loadActive(networkId: String) async throws -> [NetworkBannerAlert] {
        let trimmedId = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return [] }
        let canonical = SupabaseService.normalizedNetworkId(trimmedId)
        let rows: [NetworkBannerAlert] = try await SupabaseService.shared.fetch(
            from: "alert_reseau",
            query: [
                "network_id": "eq.\(canonical)",
                "etat": "eq.1"
            ],
            select: "id,network_id,nom,message,color,etat,created_at",
            order: "created_at.desc"
        )
        return rows.filter { SupabaseService.networkIdsMatch($0.networkId, trimmedId) }
    }

    static func loadComments(alertReseauId: Int) async throws -> [NetworkBannerAlertComment] {
        try await SupabaseService.shared.fetch(
            from: "alert_reseau_comments",
            query: ["alert_reseau_id": "eq.\(alertReseauId)"],
            select: "id,alert_reseau_id,user_id,body,author_first_name,author_last_initial,author_avatar_url,created_at",
            order: "created_at.desc"
        )
    }

    /// Résumés « X a réagi » pour le carrousel news (par alerte).
    static func loadReactionSummaries(alertIds: [Int]) async -> [Int: NetworkBannerReactionSummary] {
        let uniqueIds = Array(Set(alertIds)).sorted()
        guard !uniqueIds.isEmpty else { return [:] }

        let idList = uniqueIds.map(String.init).joined(separator: ",")
        let comments: [NetworkBannerAlertComment] = (try? await SupabaseService.shared.fetch(
            from: "alert_reseau_comments",
            query: ["alert_reseau_id": "in.(\(idList))"],
            select: "id,alert_reseau_id,user_id,body,author_first_name,author_last_initial,author_avatar_url,created_at",
            order: "created_at.desc"
        )) ?? []

        var grouped: [Int: [NetworkBannerAlertComment]] = [:]
        for comment in comments {
            grouped[comment.alertReseauId, default: []].append(comment)
        }

        var result: [Int: NetworkBannerReactionSummary] = [:]
        for id in uniqueIds {
            result[id] = NetworkBannerReactionSummary(comments: grouped[id] ?? [])
        }
        return result
    }

    static func postComment(
        alertReseauId: Int,
        body: String,
        userId: String,
        firstName: String,
        lastInitial: String?,
        avatarUrl: String?
    ) async throws {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SupabaseError.decodingError("Commentaire vide")
        }
        let capped = String(trimmed.prefix(1000))
        let first = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty else {
            throw SupabaseError.decodingError("Prénom manquant pour publier un commentaire")
        }
        let initial = lastInitial?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .first
            .map { String($0).uppercased() }

        try await SupabaseService.shared.insert(
            into: "alert_reseau_comments",
            values: NetworkBannerCommentInsertPayload(
                alertReseauId: alertReseauId,
                userId: userId,
                body: capped,
                authorFirstName: first,
                authorLastInitial: initial,
                authorAvatarUrl: avatarUrl
            )
        )
    }

    static func deleteComment(id: Int) async throws {
        try await SupabaseService.shared.delete(
            from: "alert_reseau_comments",
            query: ["id": "eq.\(id)"]
        )
    }
}

enum NetworkBannerContrast {
    static func text(on color: Color) -> Color {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .white }
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.55 ? .black : .white
    }
}
