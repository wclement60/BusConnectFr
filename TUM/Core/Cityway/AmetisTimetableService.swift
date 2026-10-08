import Foundation

// MARK: - Erreurs

enum AmetisTimetableError: LocalizedError {
    case invalidURL
    case http(Int)
    case emptyCatalog
    case decoding

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "URL Amétis invalide."
        case .http(let code):
            return "Amétis HTTP \(code)"
        case .emptyCatalog:
            return "Aucune fiche horaire PDF Amétis n'est publiée pour le moment."
        case .decoding:
            return "Impossible de lire le catalogue de fiches horaires Amétis."
        }
    }
}

// MARK: - Service

/// Catalogue des fiches horaires PDF Amétis (Keolis Amiens / KEOL).
///
/// Source WordPress (pas Cityway). La page générique
/// `…/telecharger-nos-fiches-horaires/` n’est pas toujours la saison courante
/// (ex. rentrée 2026 = `…/horaires-au-31-aout-2026/`). On découvre les pages
/// candidates (accueil + API WP) et on garde le catalogue dont les PDF sont
/// les plus récents (`uploads-prod/YYYY/MM`).
///
/// PDFs hébergés sur `storage.googleapis.com/is-wp-80-prod/…` (accès direct).
/// Couleurs / codes enrichis via Instant System network 80.
actor AmetisTimetableService {
    static let shared = AmetisTimetableService()

    static let catalogURL = "https://www.ametis.fr/telecharger-nos-fiches-horaires/"
    static let siteOrigin = "https://www.ametis.fr"
    static let wordpressCatalogSearchURL =
        "https://www.ametis.fr/wp-json/wp/v2/pages?search=horaires&per_page=20"
    static let instantSystemLinesURL =
        "https://prod.instant-system.com/InstantCore/v3/networks/80/lines"

    private let session: URLSession
    private var cache: (date: Date, lines: [CitywayLine])?
    private let cacheTtl: TimeInterval = 15 * 60

    private init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchLines(force: Bool = false) async throws -> [CitywayLine] {
        if !force, let cache, Date().timeIntervalSince(cache.date) < cacheTtl {
            return cache.lines
        }

        let documents = try await fetchCurrentDocuments()
        guard !documents.isEmpty else { throw AmetisTimetableError.emptyCatalog }

        let meta = (try? await fetchInstantSystemLineMeta()) ?? [:]
        let lines = Self.citywayLines(from: documents, meta: meta)
        cache = (Date(), lines)
        return lines
    }

    // MARK: - HTTP

    private func fetchHTML(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw AmetisTimetableError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("BusConnect/TUM", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AmetisTimetableError.http(http.statusCode)
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw AmetisTimetableError.decoding
        }
        return html
    }

    /// Pages catalogue (générique + saison) ; on retient celle aux PDF les plus récents.
    private func fetchCurrentDocuments() async throws -> [Document] {
        let urls = await discoverCatalogURLs()
        var best: [Document] = []
        var bestScore = -1

        for url in urls {
            let html: String
            do {
                html = try await fetchHTML(url)
            } catch {
                continue
            }
            let documents = Self.parseDocuments(from: html)
            let score = Self.catalogScore(documents)
            if score > bestScore {
                bestScore = score
                best = documents
            }
        }
        return best
    }

    private func discoverCatalogURLs() async -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()

        func append(_ raw: String) {
            guard let normalized = Self.normalizeCatalogURL(raw) else { return }
            if seen.insert(normalized).inserted {
                ordered.append(normalized)
            }
        }

        append(Self.catalogURL)

        if let wp = try? await fetchWordPressCatalogURLs() {
            wp.forEach(append)
        }

        if let home = try? await fetchHTML(Self.siteOrigin + "/") {
            Self.discoverCatalogURLs(in: home).forEach(append)
        }

        return ordered
    }

    private func fetchWordPressCatalogURLs() async throws -> [String] {
        guard let url = URL(string: Self.wordpressCatalogSearchURL) else { return [] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("BusConnect/TUM", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return []
        }
        guard let pages = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        var urls: [String] = []
        for page in pages {
            let slug = (page["slug"] as? String) ?? ""
            let title = ((page["title"] as? [String: Any])?["rendered"] as? String) ?? ""
            guard Self.isCatalogPage(slug: slug, title: title) else { continue }
            if let link = page["link"] as? String, !link.isEmpty {
                urls.append(link)
            }
        }
        return urls
    }

    private struct InstantLineMeta {
        let code: String
        let name: String?
        let color: String?
        let textColor: String?
    }

    private func fetchInstantSystemLineMeta() async throws -> [String: InstantLineMeta] {
        guard let url = URL(string: Self.instantSystemLinesURL) else { return [:] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("BusConnect/TUM", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return [:]
        }

        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let lines = root["lines"] as? [[String: Any]]
        else { return [:] }

        var map: [String: InstantLineMeta] = [:]
        for line in lines {
            guard (line["mode"] as? String)?.uppercased() == "BUS" else { continue }
            guard let code = (line["sName"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !code.isEmpty
            else { continue }
            let key = code.uppercased()
            map[key] = InstantLineMeta(
                code: code,
                name: line["lName"] as? String,
                color: Self.normalizeHex(line["color"] as? String),
                textColor: Self.normalizeHex(line["textColor"] as? String)
            )
        }
        return map
    }

    // MARK: - HTML parse

    private struct Document {
        let lineCode: String
        let title: String
        let url: URL
        let filename: String
    }

    private static func isCatalogPage(slug: String, title: String) -> Bool {
        let s = slug.lowercased()
        let t = title.lowercased()
        if s.contains("fiche") && s.contains("horaire") { return true }
        if s.contains("horaires-au-") { return true }
        if t.contains("fiches horaires") { return true }
        if t.contains("horaires au") { return true }
        return false
    }

    private static func normalizeCatalogURL(_ raw: String) -> String? {
        var value = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("/") {
            value = siteOrigin + value
        }
        guard let url = URL(string: value), let host = url.host?.lowercased() else { return nil }
        guard host == "www.ametis.fr" || host == "ametis.fr" else { return nil }
        var path = url.path
        if path.isEmpty { path = "/" }
        if !path.hasSuffix("/") { path += "/" }
        return siteOrigin + path
    }

    private static func discoverCatalogURLs(in html: String) -> [String] {
        let pattern = #"(?:https://(?:www\.)?ametis\.fr)?/(?:telecharger-nos-fiches-horaires|horaires-au-)[^\"'\s>#?]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var urls: [String] = []
        var seen = Set<String>()
        for match in regex.matches(in: html, range: range) {
            guard let r = Range(match.range, in: html) else { continue }
            var raw = String(html[r])
            if let q = raw.firstIndex(of: "?") { raw = String(raw[..<q]) }
            guard let normalized = normalizeCatalogURL(raw) else { continue }
            if seen.insert(normalized).inserted {
                urls.append(normalized)
            }
        }
        return urls
    }

    /// Plus le `YYYYMM` des PDF (`uploads-prod/2026/07`) est élevé, plus le catalogue est récent.
    private static func catalogScore(_ documents: [Document]) -> Int {
        guard !documents.isEmpty else { return -1 }
        var maxYearMonth = 0
        for document in documents {
            maxYearMonth = max(maxYearMonth, uploadYearMonth(document.url) ?? 0)
        }
        return maxYearMonth * 1000 + min(documents.count, 999)
    }

    private static func uploadYearMonth(_ url: URL) -> Int? {
        let path = url.absoluteString
        guard let regex = try? NSRegularExpression(pattern: #"uploads-prod/(\d{4})/(\d{2})/"#),
              let match = regex.firstMatch(
                in: path,
                range: NSRange(path.startIndex..<path.endIndex, in: path)
              ),
              match.numberOfRanges >= 3,
              let yearRange = Range(match.range(at: 1), in: path),
              let monthRange = Range(match.range(at: 2), in: path),
              let year = Int(path[yearRange]),
              let month = Int(path[monthRange])
        else { return nil }
        return year * 100 + month
    }

    private static func parseDocuments(from html: String) -> [Document] {
        // Captures <a href="…pdf…">title</a> (éventuellement multiligne).
        let pattern = #"<a\b[^>]*href=["']([^"']+\.pdf)["'][^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }

        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var docs: [Document] = []
        var seen = Set<String>()

        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges >= 3,
                  let hrefRange = Range(match.range(at: 1), in: html),
                  let titleRange = Range(match.range(at: 2), in: html)
            else { continue }

            var href = String(html[hrefRange])
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if href.hasPrefix("//") {
                href = "https:" + href
            } else if href.hasPrefix("/") {
                href = siteOrigin + href
            }

            // Ignore les PDF hors fiches (accessibilité, etc.).
            let lower = href.lowercased()
            if lower.contains("accessibilite") || lower.contains("rgaa") || lower.contains("declaration") {
                continue
            }
            guard lower.contains("storage.googleapis.com")
                    || lower.contains("ametis.fr")
                    || lower.contains("is-wp-80")
            else { continue }

            guard let url = URL(string: href) else { continue }
            if !seen.insert(url.absoluteString).inserted { continue }

            let rawTitle = String(html[titleRange])
            let title = stripTags(rawTitle)
            let filename = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            let imageName = firstImageFilename(in: rawTitle)
            guard let code = extractLineCode(
                filename: filename,
                title: title,
                imageFilename: imageName
            ) else { continue }

            docs.append(
                Document(
                    lineCode: code,
                    title: title.isEmpty ? "Ligne \(code)" : title,
                    url: url,
                    filename: filename
                )
            )
        }
        return docs
    }

    private static func stripTags(_ raw: String) -> String {
        var text = raw
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#8211;", with: "–")
            .replacingOccurrences(of: "\u{200B}", with: "")
        return text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractLineCode(
        filename: String,
        title: String?,
        imageFilename: String? = nil
    ) -> String? {
        let name = filename.removingPercentEncoding ?? filename
        if let code = codeFromPDFFilename(name) {
            return normalizeNavetteCode(code, filename: name, title: title)
        }
        if let imageFilename {
            let image = imageFilename.removingPercentEncoding ?? imageFilename
            if let code = codeFromImageFilename(image) {
                return normalizeNavetteCode(code, filename: name, title: title)
            }
        }
        return nil
    }

    private static func firstImageFilename(in html: String) -> String? {
        let pattern = #"src=["']([^"']+\.(?:png|jpe?g|webp|svg))["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(
                in: html,
                range: NSRange(html.startIndex..<html.endIndex, in: html)
              ),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: html)
        else { return nil }
        let href = String(html[range])
        return URL(string: href)?.lastPathComponent ?? href.split(separator: "/").last.map(String.init)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func capturedGroup(_ match: NSTextCheckingResult, at index: Int, in text: String) -> String? {
        guard match.numberOfRanges > index, let range = Range(match.range(at: index), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func codeFromPDFFilename(_ name: String) -> String? {
        if let match = firstMatch(#"(?i)Fiche_Nemo_(\d+)"#, in: name),
           let number = capturedGroup(match, at: 1, in: name) {
            return "N" + number
        }
        if firstMatch(#"(?i)Fiche_Lianes"#, in: name) != nil { return "L" }
        if firstMatch(#"(?i)Fiche_CDV"#, in: name) != nil { return "CDV" }
        if let match = firstMatch(#"(?i)Fiche_L_([A-Za-z0-9]+)(?:_Web|\.pdf)"#, in: name),
           let code = capturedGroup(match, at: 1, in: name) {
            return code.uppercased()
        }
        if let match = firstMatch(#"(?i)Fiche_([A-Za-z0-9]+)_Web"#, in: name),
           let code = capturedGroup(match, at: 1, in: name) {
            return code.uppercased()
        }
        if let match = firstMatch(#"(?i)FH[_-]NAV[_-]([A-Za-z0-9]+)"#, in: name),
           let code = capturedGroup(match, at: 1, in: name) {
            return code.uppercased()
        }
        if let match = firstMatch(#"(?i)^NAV[_-]([A-Za-z0-9]+)"#, in: name),
           let code = capturedGroup(match, at: 1, in: name) {
            return code.uppercased()
        }
        if let match = firstMatch(#"(?i)^R(\d+)\.pdf$"#, in: name),
           let number = capturedGroup(match, at: 1, in: name) {
            return "R" + number
        }
        if let match = firstMatch(#"(?i)^T(\d+)\.pdf$"#, in: name),
           let number = capturedGroup(match, at: 1, in: name) {
            return "T" + number
        }
        return nil
    }

    private static func codeFromImageFilename(_ name: String) -> String? {
        let base = (name as NSString).lastPathComponent
        if let match = firstMatch(#"(?i)^n(\d+)\."#, in: base),
           let number = capturedGroup(match, at: 1, in: base) {
            return "N" + number
        }
        if firstMatch(#"(?i)^lianes"#, in: base) != nil { return "L" }
        if firstMatch(#"(?i)^cdv"#, in: base) != nil { return "CDV" }
        if let match = firstMatch(#"(?i)NAV[_-]M(\d+)"#, in: base),
           let number = capturedGroup(match, at: 1, in: base) {
            return "M" + number
        }
        if firstMatch(#"(?i)NAV[_-]TOUSSAINT"#, in: base) != nil { return "NAVC" }
        if firstMatch(#"(?i)NAV[_-]PDM"#, in: base) != nil { return "PDM" }
        if let match = firstMatch(#"(?i)^(R\d+)\."#, in: base),
           let code = capturedGroup(match, at: 1, in: base) {
            return code.uppercased()
        }
        if let match = firstMatch(#"(?i)^(T\d+)\."#, in: base),
           let code = capturedGroup(match, at: 1, in: base) {
            return code.uppercased()
        }
        if let match = firstMatch(#"(?i)^(\d+)\."#, in: base),
           let code = capturedGroup(match, at: 1, in: base) {
            return code
        }
        return nil
    }

    /// Instant System : navette Toussaint = `NAVC` (fiches `FH_NAV_T`).
    private static func normalizeNavetteCode(_ code: String, filename: String, title: String?) -> String {
        let upper = code.uppercased()
        let blob = (filename + " " + (title ?? "")).uppercased()
        if upper == "TOUSSAINT" { return "NAVC" }
        if upper == "T", blob.contains("NAV") || blob.contains("TOUSSAINT") {
            return "NAVC"
        }
        return code
    }

    // MARK: - Mapping

    private static func citywayLines(
        from documents: [Document],
        meta: [String: InstantLineMeta]
    ) -> [CitywayLine] {
        var lines: [CitywayLine] = []

        for (index, doc) in documents.enumerated() {
            let codes = expandCodes(doc.lineCode, meta: meta)
            for (offset, code) in codes.enumerated() {
                let info = meta[code.uppercased()]
                let attachment = CitywayAttachment(
                    name: doc.filename,
                    description: doc.title,
                    url: doc.url.absoluteString
                )
                lines.append(
                    CitywayLine(
                        id: stableId(for: "\(code)-\(doc.url.absoluteString)-\(offset)"),
                        code: code,
                        number: code,
                        name: info?.name ?? doc.title,
                        color: info?.color,
                        textColor: info?.textColor,
                        order: index * 10 + offset,
                        networkId: InstantSystemNetworkSource.ametis.networkId,
                        isPublished: true,
                        isCancelled: false,
                        isDeleted: false,
                        attachements: [attachment],
                        lineDirections: nil
                    )
                )
            }
        }

        return lines.sorted { ($0.order ?? 0) < ($1.order ?? 0) }
    }

    /// `5` → `5A` + `5B` si Instant System les connaît ; sinon garde le code brut.
    private static func expandCodes(_ code: String, meta: [String: InstantLineMeta]) -> [String] {
        let upper = code.uppercased()
        if meta[upper] != nil { return [code] }

        // Ex. fiche « 5 » → Instant System 5A / 5B (une lettre de variante).
        let variants = meta.keys
            .filter { key in
                guard key.hasPrefix(upper), key.count == upper.count + 1 else { return false }
                guard let last = key.last else { return false }
                return last.isLetter && last.isUppercase
            }
            .sorted()
        if !variants.isEmpty { return variants }

        return [code]
    }

    private static func stableId(for key: String) -> Int {
        var hash = 5381
        for byte in key.uppercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        return abs(hash) &+ 800_000
    }

    private static func normalizeHex(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8 else { return nil }
        return "#" + value.prefix(6)
    }
}
