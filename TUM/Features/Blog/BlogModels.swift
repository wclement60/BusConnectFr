import Foundation

// MARK: - Blog (aligné Bus Connect FR / Supabase)

struct BlogCategory: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let slug: String
    let description: String?
    let sortOrder: Int?

    var displayDescription: String {
        (description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct BlogAuthor: Decodable, Hashable {
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?

    var displayName: String {
        let name = [firstName, lastName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name.isEmpty ? "Bus Connect" : name
    }

    var initials: String {
        let first = firstName?.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? ""
        let last = lastName?.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? ""
        let value = (first + last).uppercased()
        return value.isEmpty ? "?" : value
    }

    var avatarURL: URL? {
        Self.resolveAvatarURL(avatarUrl)
    }

    static func resolveAvatarURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return URL(string: Config.supabaseURL + "/storage/v1/object/public/user-avatars/\(raw)")
    }
}

private struct BlogCommentCountRow: Decodable {
    let count: Int
}

struct BlogPost: Decodable, Identifiable, Hashable {
    let id: String
    let slug: String
    let title: String
    let excerpt: String?
    let content: String?
    let coverImageUrl: String?
    let publishedAt: Date?
    let createdAt: Date?
    let updatedAt: Date?
    let networkId: String?
    let networkName: String?
    let category: BlogCategory?
    let author: BlogAuthor?
    let commentCount: Int
    let viewCount: Int

    var coverURL: URL? {
        guard let coverImageUrl, !coverImageUrl.isEmpty else { return nil }
        return URL(string: coverImageUrl)
    }

    var displayExcerpt: String {
        let text = (excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        return BlogHTML.plainText(from: content ?? "")
    }

    var readingTimeLabel: String? {
        let plain = BlogHTML.plainText(from: content ?? "")
        let words = plain.split { $0.isWhitespace || $0.isNewline }.count
        guard words > 0 else { return nil }
        let minutes = max(1, Int(ceil(Double(words) / 200.0)))
        return "\(minutes) min"
    }

    private enum CodingKeys: String, CodingKey {
        case id, slug, title, excerpt, content
        case coverImageUrl
        case publishedAt, createdAt, updatedAt
        case networkId, networkName
        case category, author
        case commentCount
        case viewCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = try c.decode(String.self, forKey: .slug)
        title = try c.decode(String.self, forKey: .title)
        excerpt = try c.decodeIfPresent(String.self, forKey: .excerpt)
        content = try c.decodeIfPresent(String.self, forKey: .content)
        coverImageUrl = try c.decodeIfPresent(String.self, forKey: .coverImageUrl)
        publishedAt = try c.decodeIfPresent(Date.self, forKey: .publishedAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        networkId = try c.decodeIfPresent(String.self, forKey: .networkId)
        networkName = try c.decodeIfPresent(String.self, forKey: .networkName)
        category = try c.decodeIfPresent(BlogCategory.self, forKey: .category)
        author = try c.decodeIfPresent(BlogAuthor.self, forKey: .author)
        if let rows = try c.decodeIfPresent([BlogCommentCountRow].self, forKey: .commentCount) {
            commentCount = rows.first?.count ?? 0
        } else {
            commentCount = 0
        }
        viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount) ?? 0
    }
}

struct BlogComment: Decodable, Identifiable, Hashable {
    let id: String
    let postId: String
    let userId: String
    let body: String
    let authorFirstName: String?
    let authorAvatarUrl: String?
    let createdAt: Date?

    var displayName: String {
        let first = (authorFirstName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return first.isEmpty ? "Voyageur" : first
    }

    var initials: String {
        let first = displayName.first.map(String.init)?.uppercased() ?? "?"
        return first
    }

    var avatarURL: URL? {
        BlogAuthor.resolveAvatarURL(authorAvatarUrl)
    }
}

enum BlogHTML {
    static func sanitize(_ html: String) -> String {
        html
            .replacingOccurrences(of: #"<script[\s\S]*?</script>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<style[\s\S]*?</style>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<iframe[\s\S]*?</iframe>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<object[\s\S]*?</object>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\son\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "javascript:", with: "", options: .caseInsensitive)
    }

    /// Retire la 1ʳᵉ image du HTML si c’est la même que la cover (évite le doublon hero + corps).
    static func strippingLeadingCover(from html: String, coverURL: String?) -> String {
        guard let coverURL, !coverURL.isEmpty else { return html }
        let normalizedCover = normalizeURLString(coverURL)
        guard !normalizedCover.isEmpty else { return html }

        let pattern = #"(?i)^\s*(?:<p>\s*)?(?:<figure[^>]*>\s*)?<img\b[^>]*\bsrc\s*=\s*([\"'])([^\"']+)\1[^>]*>\s*(?:</figure>\s*)?(?:</p>\s*)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return html }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges >= 3,
              let srcRange = Range(match.range(at: 2), in: html) else {
            return html
        }

        let src = String(html[srcRange])
        guard normalizeURLString(src) == normalizedCover
                || src.contains(normalizedCover)
                || normalizedCover.contains(normalizeURLString(src)) else {
            return html
        }

        return regex.stringByReplacingMatches(in: html, options: [], range: match.range, withTemplate: "")
    }

    /// Retire un h1–h3 d’ouverture qui reprend le titre (évite le doublon hero + corps).
    static func strippingLeadingTitle(from html: String, title: String) -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !html.isEmpty else { return html }
        let escaped = NSRegularExpression.escapedPattern(for: trimmedTitle)
        let pattern = "(?is)^\\s*<h([1-3])\\b[^>]*>\\s*" + escaped + "\\s*</h\\1>\\s*"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return html }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.stringByReplacingMatches(in: html, options: [], range: range, withTemplate: "")
    }

    private static func normalizeURLString(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: value) {
            value = url.absoluteString
        }
        if let q = value.firstIndex(of: "?") {
            value = String(value[..<q])
        }
        return value
    }

    static func plainText(from html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"</p>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        return text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func wrappedDocument(bodyHTML: String, isDark: Bool) -> String {
        let fg = isDark ? "#F5F5F7" : "#1C1C1E"
        let muted = isDark ? "#A1A1A6" : "#6C6C70"
        let link = isDark ? "#64D2FF" : "#007AFF"
        let codeBg = isDark ? "#2C2C2E" : "#F2F2F7"
        let safe = sanitize(bodyHTML)
        return """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1" />
          <style>
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            html, body {
              margin: 0; padding: 0;
              width: 100%;
              max-width: 100%;
              overflow-x: hidden;
              background: transparent;
              color: \(fg);
              font: -apple-system-body;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
              font-size: 17px;
              line-height: 1.55;
              -webkit-text-size-adjust: 100%;
              word-wrap: break-word;
              overflow-wrap: anywhere;
            }
            body { padding: 0 2px 8px; box-sizing: border-box; }
            * { box-sizing: border-box; max-width: 100%; }
            p { margin: 0 0 1em; }
            h1,h2,h3,h4 { margin: 1.2em 0 0.5em; line-height: 1.25; font-weight: 700; }
            h1 { font-size: 1.45em; } h2 { font-size: 1.28em; } h3 { font-size: 1.12em; }
            a { color: \(link); text-decoration: underline; }
            ul, ol { padding-left: 1.3em; margin: 0 0 1em; }
            li { margin: 0.25em 0; }
            blockquote {
              margin: 0 0 1em; padding: 0.2em 0 0.2em 0.9em;
              border-left: 3px solid \(muted); color: \(muted);
            }
            img {
              max-width: 100%; height: auto; border-radius: 12px;
              display: block; margin: 1em auto;
            }
            figure { margin: 1em 0; }
            figcaption { font-size: 13px; color: \(muted); text-align: center; margin-top: 0.4em; }
            pre, code {
              font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
              font-size: 0.92em;
              background: \(codeBg);
              border-radius: 8px;
            }
            code { padding: 0.1em 0.35em; }
            pre { padding: 12px; overflow-x: auto; }
            pre code { padding: 0; background: transparent; }
            hr { border: none; border-top: 1px solid \(muted); opacity: 0.35; margin: 1.4em 0; }
            table { width: 100%; border-collapse: collapse; margin: 1em 0; font-size: 0.95em; }
            th, td { border: 1px solid \(muted); padding: 8px; text-align: left; opacity: 0.95; }
          </style>
        </head>
        <body>\(safe)</body>
        </html>
        """
    }
}

enum BlogDateFormatting {
    private static let medium: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.setLocalizedDateFormatFromTemplate("d MMMM yyyy")
        return f
    }()

    private static let shortRelative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.unitsStyle = .short
        return f
    }()

    static func long(_ date: Date?) -> String? {
        guard let date else { return nil }
        return medium.string(from: date)
    }

    static func relative(_ date: Date?) -> String? {
        guard let date else { return nil }
        return shortRelative.localizedString(for: date, relativeTo: Date())
    }
}
