import Foundation

// MARK: - Erreurs

enum IleviaTimetableError: LocalizedError {
    case invalidURL
    case http(Int)
    case missingListPdf
    case decoding
    case emptyCatalog

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "URL Ilévia invalide."
        case .http(let code):
            return "Ilévia HTTP \(code)"
        case .missingListPdf:
            return "Catalogue de fiches horaires introuvable sur ilevia.fr."
        case .decoding:
            return "Impossible de lire le catalogue de fiches horaires Ilévia."
        case .emptyCatalog:
            return "Aucune fiche horaire PDF Ilévia n'est publiée pour le moment."
        }
    }
}

// MARK: - Document brut

struct IleviaTimetableDocument: Hashable {
    let lineCode: String
    let title: String
    let category: String?
    let pageTitle: String?
    let slug: String?
    let filename: String
    let url: URL
}

// MARK: - Service

/// Catalogue des fiches horaires PDF Ilévia.
///
/// Source : pages Next.js `ilevia.fr/se-deplacer/horaires…` (objet RSC `listPdf`).
/// Le site et `media.ilevia.fr` sont derrière Cloudflare → on passe par le proxy
/// bus-connect (`Config.proxyURL/proxy`), comme pour le temps réel Ilévia.
actor IleviaTimetableService {
    static let shared = IleviaTimetableService()

    static let mediaBaseURL = "https://media.ilevia.fr/prod-cms/"
    static let siteOrigin = "https://www.ilevia.fr"
    static let indexPath = "/se-deplacer/horaires"

    private static let fallbackPagePaths = [
        "/se-deplacer/horaires/ete-bus-lianes-tramway",
        "/se-deplacer/horaires/horaires-d-ete-tramway",
    ]

    private let session: URLSession
    private var cache: (date: Date, lines: [CitywayLine])?
    private let cacheTtl: TimeInterval = 15 * 60

    private init(session: URLSession = .shared) {
        self.session = session
    }

    /// `true` si l'URL pointe vers un PDF / media Ilévia à proxifier.
    static func needsProxy(_ rawURL: String) -> Bool {
        guard let host = URL(string: rawURL)?.host?.lowercased() else { return false }
        return host.contains("ilevia.fr") || host.contains("media.ilevia.fr")
    }

    /// Construit l'URL proxy pour contourner Cloudflare.
    static func proxiedURL(for rawURL: String) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard needsProxy(trimmed) else { return URL(string: trimmed) }
        var components = URLComponents(string: Config.proxyURL + "/proxy")
        components?.queryItems = [URLQueryItem(name: "url", value: trimmed)]
        return components?.url
    }

    static func mediaURL(filename: String) -> URL? {
        let cleaned = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: mediaBaseURL + cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    /// Lignes Cityway synthétiques (même UI que Oise Mob) avec pièces jointes PDF.
    func fetchLines(force: Bool = false) async throws -> [CitywayLine] {
        if !force, let cache, Date().timeIntervalSince(cache.date) < cacheTtl {
            return cache.lines
        }

        let documents = try await fetchDocuments()
        let lines = Self.citywayLines(from: documents)
        guard !lines.isEmpty else { throw IleviaTimetableError.emptyCatalog }

        cache = (Date(), lines)
        return lines
    }

    // MARK: - Fetch / parse

    private func fetchDocuments() async throws -> [IleviaTimetableDocument] {
        let indexHTML = try await fetchHTML(path: Self.indexPath)
        var paths = Self.discoverPagePaths(in: indexHTML)
        if paths.isEmpty { paths = Self.fallbackPagePaths }

        var seen = Set<String>()
        var documents: [IleviaTimetableDocument] = []

        for path in paths {
            let html = try await fetchHTML(path: path)
            guard let listPdf = try Self.extractListPdf(from: html) else { continue }
            let pageTitle = listPdf["title"] as? String
            let categories = listPdf["categories"] as? [[String: Any]] ?? []
            for category in categories {
                let categoryTitle = category["title"] as? String
                let docs = category["documents"] as? [[String: Any]] ?? []
                for doc in docs {
                    guard
                        let file = doc["file"] as? [String: Any],
                        let filename = file["filename"] as? String,
                        filename.lowercased().hasSuffix(".pdf"),
                        let mediaURL = Self.mediaURL(filename: filename)
                    else { continue }

                    let key = mediaURL.absoluteString
                    if seen.contains(key) { continue }
                    seen.insert(key)

                    let title = (doc["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let slug = doc["slug"] as? String
                    let code = Self.extractLineCode(
                        slug: slug,
                        filename: filename,
                        title: title
                    ) ?? "PDF"

                    documents.append(
                        IleviaTimetableDocument(
                            lineCode: code,
                            title: (title?.isEmpty == false ? title! : filename),
                            category: categoryTitle,
                            pageTitle: pageTitle,
                            slug: slug,
                            filename: filename,
                            url: mediaURL
                        )
                    )
                }
            }
        }

        if documents.isEmpty { throw IleviaTimetableError.emptyCatalog }
        return documents
    }

    private func fetchHTML(path: String) async throws -> String {
        let direct = Self.siteOrigin + path
        guard let url = Self.proxiedURL(for: direct) else {
            throw IleviaTimetableError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("BusConnect/TUM", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 35

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw IleviaTimetableError.http(http.statusCode)
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw IleviaTimetableError.decoding
        }
        return html
    }

    private static func discoverPagePaths(in html: String) -> [String] {
        let pattern = #"/se-deplacer/horaires/[a-zA-Z0-9\-]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, range: range)
        var ordered: [String] = []
        var seen = Set<String>()
        for match in matches {
            guard let r = Range(match.range, in: html) else { continue }
            let path = String(html[r])
            if seen.insert(path).inserted {
                ordered.append(path)
            }
        }
        return ordered
    }

    /// Extrait l'objet JSON `listPdf` du payload RSC Next.js.
    private static func extractListPdf(from html: String) throws -> [String: Any]? {
        let escapedMarker = "listPdf\\\":"
        let plainMarker = "listPdf\":"
        let raw: String
        let escaped: Bool
        if let range = html.range(of: escapedMarker) {
            raw = String(html[range.upperBound...])
            escaped = true
        } else if let range = html.range(of: plainMarker) {
            raw = String(html[range.upperBound...])
            escaped = false
        } else {
            return nil
        }

        let objectText = unescapeRSCObject(raw, escaped: escaped)
        guard let data = objectText.data(using: .utf8) else {
            throw IleviaTimetableError.decoding
        }
        let json = try JSONSerialization.jsonObject(with: data)
        return json as? [String: Any]
    }

    private static func unescapeRSCObject(_ raw: String, escaped: Bool) -> String {
        var out = ""
        out.reserveCapacity(min(raw.count, 256_000))
        var depth = 0
        var started = false
        var i = raw.startIndex

        while i < raw.endIndex {
            let ch = raw[i]
            if escaped, ch == "\\" {
                let next = raw.index(after: i)
                guard next < raw.endIndex else { break }
                let nxt = raw[next]
                switch nxt {
                case "\"":
                    out.append("\"")
                    i = raw.index(after: next)
                    continue
                case "\\":
                    out.append("\\")
                    i = raw.index(after: next)
                    continue
                case "n":
                    out.append("\n")
                    i = raw.index(after: next)
                    continue
                case "u":
                    let hexStart = raw.index(after: next)
                    if let hexEnd = raw.index(hexStart, offsetBy: 4, limitedBy: raw.endIndex),
                       let value = UInt32(raw[hexStart..<hexEnd], radix: 16),
                       let scalar = UnicodeScalar(value) {
                        out.append(Character(scalar))
                        i = hexEnd
                        continue
                    }
                    out.append(nxt)
                    i = raw.index(after: next)
                    continue
                default:
                    out.append(nxt)
                    i = raw.index(after: next)
                    continue
                }
            }

            if ch == "{" {
                depth += 1
                started = true
            } else if ch == "}" {
                depth -= 1
            }
            out.append(ch)
            i = raw.index(after: i)
            if started && depth == 0 { break }
        }
        return out
    }

    // MARK: - Mapping

    private static func citywayLines(from documents: [IleviaTimetableDocument]) -> [CitywayLine] {
        var grouped: [String: (code: String, title: String, order: Int, attachments: [CitywayAttachment])] = [:]
        var orderCounter = 0

        for doc in documents {
            let key = doc.lineCode.uppercased()
            let attachment = CitywayAttachment(
                name: doc.filename,
                description: doc.title,
                url: doc.url.absoluteString
            )
            if var existing = grouped[key] {
                existing.attachments.append(attachment)
                // Garde le titre le plus « descriptif ».
                if doc.title.count > existing.title.count {
                    existing.title = doc.title
                }
                grouped[key] = existing
            } else {
                grouped[key] = (
                    code: doc.lineCode,
                    title: doc.title,
                    order: orderCounter,
                    attachments: [attachment]
                )
                orderCounter += 1
            }
        }

        return grouped.values
            .sorted { $0.order < $1.order }
            .enumerated()
            .map { index, entry in
                CitywayLine(
                    id: Self.stableId(for: entry.code),
                    code: entry.code,
                    number: entry.code,
                    name: entry.title,
                    color: nil,
                    textColor: nil,
                    order: index,
                    networkId: IleviaTrafficSource.catalogNetworkId,
                    isPublished: true,
                    isCancelled: false,
                    isDeleted: false,
                    attachements: entry.attachments,
                    lineDirections: nil
                )
            }
    }

    private static func stableId(for code: String) -> Int {
        var hash = 5381
        for byte in code.uppercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        // Évite 0 / négatifs pour Identifiable.
        return abs(hash) &+ 900_000
    }

    static func extractLineCode(slug: String?, filename: String?, title: String?) -> String? {
        if let slug,
           let match = slug.range(of: #"(?i)(?:bus|tram|ligne|liane|citadine|corolle)[-_]?([a-z0-9]+)"#, options: .regularExpression) {
            let full = String(slug[match])
            if let codeRange = full.range(of: #"[A-Za-z0-9]+$"#, options: .regularExpression) {
                let code = String(full[codeRange])
                if !code.isEmpty { return normalizeCode(code) }
            }
        }

        if let filename,
           let match = filename.range(of: #"fiche-([A-Za-z0-9]+)-web\.pdf"#, options: .regularExpression) {
            let piece = String(filename[match])
            if let codeRange = piece.range(of: #"(?<=fiche-)[A-Za-z0-9]+(?=-web)"#, options: .regularExpression) {
                return normalizeCode(String(piece[codeRange]))
            }
        }

        if let title,
           let match = title.range(
            of: #"(?i)\b(?:liane|ligne|citadine|corolle|tramway)\s*([A-Za-z0-9]+)\b"#,
            options: .regularExpression
           ) {
            let piece = String(title[match])
            if let codeRange = piece.range(of: #"[A-Za-z0-9]+$"#, options: .regularExpression) {
                return normalizeCode(String(piece[codeRange]))
            }
        }

        return nil
    }

    private static func normalizeCode(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Fiches tram publiées "RT" ; GTFS / app = TRAM ou 71.
        if upper == "RT" { return "TRAM" }
        return upper
    }
}
