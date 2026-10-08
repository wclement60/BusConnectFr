import Foundation
import ObjectiveC
import SwiftUI
import UIKit
import WebKit

// MARK: - Configuration (InfoImageGenerator.js)

struct InfoImageColorPreset: Identifiable {
    let id = UUID()
    let name: String
    let background: String
    let text: String
}

enum InfoImageIconType: String, CaseIterable, Identifiable {
    case exclamation
    case exclamationCircle = "exclamation-circle"
    case info
    case bus
    case bullhorn
    case tools
    case calendar
    case burst
    case snowflake
    case bolt
    case rain
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .exclamation: return "Alerte"
        case .exclamationCircle: return "Attention"
        case .info: return "Info"
        case .bus: return "Bus"
        case .bullhorn: return "Annonce"
        case .tools: return "Travaux"
        case .calendar: return "Événement"
        case .burst: return "Manifestation"
        case .snowflake: return "Neige"
        case .bolt: return "Orage"
        case .rain: return "Pluie"
        case .none: return "Aucune"
        }
    }

    var systemImage: String {
        switch self {
        case .exclamation: return "exclamationmark.circle.fill"
        case .exclamationCircle: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        case .bus: return "bus.fill"
        case .bullhorn: return "megaphone.fill"
        case .tools: return "wrench.and.screwdriver.fill"
        case .calendar: return "calendar"
        case .burst: return "sparkles"
        case .snowflake: return "snowflake"
        case .bolt: return "bolt.fill"
        case .rain: return "cloud.rain.fill"
        case .none: return "circle"
        }
    }

}

struct InfoImageFormConfig: Codable, Equatable {
    var title: String = "PERTURBATION"
    var dateText: String = ""
    var startDate: String = ""
    var endDate: String = ""
    var description: String = "En raison de travaux sur la ligne, certains arrêts ne seront pas desservis. Merci de votre compréhension."
    var showQRCode: Bool = true
    var backgroundColor: String = "#E53E3E"
    var textColor: String = "#FFFFFF"
    var iconType: String = InfoImageIconType.exclamation.rawValue
    var selectedNetworkIds: [String] = []
    var selectedRouteKeys: [String] = []
}

struct InfoImageNetworkOption: Identifiable, Hashable {
    let networkId: String
    let networkName: String
    let logoUrl: String?
    var id: String { networkId }
}

struct InfoImageRouteOption: Identifiable, Hashable {
    let routeId: String
    let networkId: String
    let shortName: String
    let color: String
    let textColor: String
    var id: String { "\(networkId)|\(routeId)" }
}

struct InfoImageSavedRecord: Identifiable, Decodable {
    let id: String
    let title: String?
    let dateText: String?
    let description: String
    let imageUrl: String?
    let svgData: String?
    let config: InfoImageFormConfig?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, title, description, config
        case dateText = "date_text"
        case imageUrl = "image_url"
        case svgData = "svg_data"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        dateText = try c.decodeIfPresent(String.self, forKey: .dateText)
        description = try c.decode(String.self, forKey: .description)
        imageUrl = try c.decodeIfPresent(String.self, forKey: .imageUrl)
        svgData = try c.decodeIfPresent(String.self, forKey: .svgData)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        config = try? c.decode(InfoImageFormConfig.self, forKey: .config)
    }
}

enum InfoImageCatalog {
    static let presetTitles = [
        "PERTURBATION", "INFORMATION", "ATTENTION", "TRAVAUX", "MODIFICATION",
        "ÉVÉNEMENT", "ALERTE", "DÉTOUR", "ANNULATION", "MOUVEMENT SOCIAL",
        "GRÈVE", "RETARD", "DÉVIATION", "FERMETURE", "RÉOUVERTURE",
        "NOUVEAU SERVICE", "SERVICE RÉDUIT", "SERVICE RENFORCÉ", "CONDITION CLIMATIQUE"
    ]

    static let colorPresets: [InfoImageColorPreset] = [
        .init(name: "Rouge", background: "#E53E3E", text: "#FFFFFF"),
        .init(name: "Orange", background: "#DD6B20", text: "#FFFFFF"),
        .init(name: "Jaune", background: "#D69E2E", text: "#1A202C"),
        .init(name: "Bleu", background: "#3182CE", text: "#FFFFFF"),
        .init(name: "Vert", background: "#38A169", text: "#FFFFFF"),
        .init(name: "Violet", background: "#805AD5", text: "#FFFFFF")
    ]
}

// MARK: - Dates (français, majuscules)

enum InfoImageDateFormatter {
    private static let months = [
        "JANVIER", "FÉVRIER", "MARS", "AVRIL", "MAI", "JUIN",
        "JUILLET", "AOÛT", "SEPTEMBRE", "OCTOBRE", "NOVEMBRE", "DÉCEMBRE"
    ]
    private static let days = [
        "DIMANCHE", "LUNDI", "MARDI", "MERCREDI", "JEUDI", "VENDREDI", "SAMEDI"
    ]

    static func formatDate(_ iso: String) -> String {
        guard let (y, m, d) = parse(iso) else { return "" }
        let cal = Calendar.current
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return "" }
        let wd = cal.component(.weekday, from: date) - 1
        return "\(days[wd]) \(d) \(months[m - 1]) \(y)"
    }

    static func generateDateText(start: String, end: String) -> String {
        if start.isEmpty && end.isEmpty { return "" }
        if end.isEmpty { return formatDate(start) }
        if start == end { return formatDate(start) }
        guard let (sy, sm, sd) = parse(start), let (ey, em, ed) = parse(end) else { return "" }
        if sm == em && sy == ey {
            return "DU \(sd) AU \(ed) \(months[sm - 1]) \(sy)"
        }
        let cal = Calendar.current
        let sDate = cal.date(from: DateComponents(year: sy, month: sm, day: sd))!
        let eDate = cal.date(from: DateComponents(year: ey, month: em, day: ed))!
        let sw = cal.component(.weekday, from: sDate) - 1
        let ew = cal.component(.weekday, from: eDate) - 1
        return "DU \(days[sw]) \(sd) \(months[sm - 1]) \(sy) AU \(days[ew]) \(ed) \(months[em - 1]) \(ey)"
    }

    private static func parse(_ iso: String) -> (Int, Int, Int)? {
        let p = iso.prefix(10).split(separator: "-")
        guard p.count == 3,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        return (y, m, d)
    }
}

// MARK: - Assets bundle (logos réseaux, QR, logo Bus Connect)

enum InfoImageBundledAssets {
    private static let templatesSubdirectory = "InfoImageTemplates"

    static func networkLogoDataURL(networkId: String) -> String? {
        guard let fileURL = BusNetwork.logoURL(for: networkId) else { return nil }
        let resolved = fileURL.isFileURL
            ? fileURL
            : (LogoFileLoader.cachedRemoteFileURL(for: fileURL) ?? fileURL)
        guard let data = try? Data(contentsOf: resolved) else { return nil }
        return dataURL(for: data, fileURL: resolved)
    }

    static func busConnectLogoFooterFragment() -> String {
        if let inner = loadSVGInner(named: "logo") {
            return """
              <svg x="80" y="0" width="240" height="88" viewBox="116 424 1022 396" preserveAspectRatio="xMidYMid meet">
                \(inner)
              </svg>
            """
        }
        guard let image = UIImage(named: "busconnect-logo"),
              let png = image.pngData() else { return "" }
        let b64 = png.base64EncodedString()
        return """
          <image x="80" y="0" width="240" height="88" href="data:image/png;base64,\(b64)" preserveAspectRatio="xMidYMid meet"/>
        """
    }

    static func qrCodeFooterFragment() -> String {
        guard let inner = loadSVGInner(named: "qr_code_busconnect") else { return "" }
        return """
          <g transform="translate(830, -70)">
            <rect x="0" y="0" width="200" height="200" rx="15" fill="#FFFFFF" opacity="0.95"/>
            <g transform="translate(10, 10) scale(0.25)">
              \(inner)
            </g>
            <text
              x="-120"
              y="210"
              text-anchor="middle"
              font-family="-apple-system, Helvetica, Arial, sans-serif"
              font-size="22"
              font-weight="normal"
              fill="#1A202C"
            >
              <tspan>Information et horaires via l'application  </tspan>
              <tspan font-weight="bold" font-size="26">BUS CONNECT</tspan>
            </text>
          </g>
        """
    }

    private static func loadSVGInner(named: String) -> String? {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: named, withExtension: "svg", subdirectory: templatesSubdirectory),
            Bundle.main.url(forResource: named, withExtension: "svg")
        ]
        guard let url = candidates.compactMap({ $0 }).first,
              let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return extractSVGInner(from: content)
    }

    private static func extractSVGInner(from svg: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<svg[^>]*>([\\s\\S]*)</svg>", options: [.caseInsensitive]),
              let match = regex.firstMatch(in: svg, range: NSRange(svg.startIndex..., in: svg)),
              let range = Range(match.range(at: 1), in: svg) else { return nil }
        return String(svg[range])
    }

    private static func dataURL(for data: Data, fileURL: URL) -> String {
        let mime: String
        switch fileURL.pathExtension.lowercased() {
        case "svg": mime = "image/svg+xml"
        case "png": mime = "image/png"
        case "webp": mime = "image/webp"
        case "jpg", "jpeg": mime = "image/jpeg"
        default: mime = "application/octet-stream"
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }
}

// MARK: - Génération SVG (infoImageService.js)

enum InfoImageSVGGenerator {
    struct EnrichedNetwork {
        let networkId: String
        let networkName: String
        let logoDataUrl: String?
    }

    struct EnrichedRoute {
        let shortName: String
        let color: String
        let textColor: String
    }

    static func generate(
        config: InfoImageFormConfig,
        networks: [EnrichedNetwork],
        routes: [EnrichedRoute],
        uniqueId: String? = nil
    ) -> String {
        let title = config.title
        let dateText = config.dateText
        let description = config.description
        let bg = config.backgroundColor
        let fg = config.textColor
        let icon = InfoImageIconType(rawValue: config.iconType) ?? .exclamation
        let hasNetworks = !networks.isEmpty
        let hasRoutes = !routes.isEmpty

        let titleFontSize = calculateTitleFontSize(title)
        let routesHeight = routesSectionHeight(routes)
        var networksHeight = 0
        if hasNetworks {
            let count = max(1, networks.count)
            let logoBlockHeight = CGFloat(52 + 36)
            let startY = 200 - logoBlockHeight / 3
            networksHeight = max(0, Int(startY + logoBlockHeight - 200))
        }

        let headerHeight = 200 + routesHeight
        let descriptionStartY = headerHeight + networksHeight + 40
        let footerReserve = config.showQRCode ? 250 : 130
        let maxDescriptionBoxHeight = CGFloat(1080 - descriptionStartY - footerReserve)
        let descLayout = descriptionLayout(
            text: description,
            maxWidth: 900,
            maxBoxHeight: maxDescriptionBoxHeight,
            maxLines: 14
        )
        let descriptionFontSize = descLayout.fontSize
        let descLines = descLayout.lines
        let lineHeight = CGFloat(descriptionFontSize) * 1.5
        let textHeight = CGFloat(descLines.count) * lineHeight
        let descriptionHeight = min(max(textHeight + 60, 200), maxDescriptionBoxHeight)
        let uniqueId = uniqueId ?? stablePreviewId(config: config)

        var svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg width="1080" height="1080" viewBox="0 0 1080 1080" xmlns="http://www.w3.org/2000/svg">
          <defs>
            <style>
              .title { font-family: -apple-system, Helvetica, Arial, sans-serif; font-weight: bold; font-size: \(titleFontSize)px; fill: \(fg); text-transform: uppercase; letter-spacing: 2px; }
              .date { font-family: -apple-system, Helvetica, Arial, sans-serif; font-weight: bold; font-size: 36px; fill: \(fg); }
              .description { font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: \(descriptionFontSize)px; fill: #1A202C; }
            </style>
            <linearGradient id="headerGradient" x1="0%" y1="0%" x2="100%" y2="100%">
              <stop offset="0%" style="stop-color:\(bg);stop-opacity:1"/>
              <stop offset="100%" style="stop-color:\(bg);stop-opacity:0.9"/>
            </linearGradient>
          </defs>
          <rect width="1080" height="1080" fill="#FFFFFF"/>
          <rect width="1080" height="200" fill="url(#headerGradient)"/>
        """

        if icon != .none {
            svg += InfoImageIconPaths.svgGroup(for: icon, fill: fg)
        }

        svg += """
          <text x="540" y="100" class="title" text-anchor="middle">\(escapeXml(title))</text>
          <text x="540" y="150" class="date" text-anchor="middle">\(escapeXml(dateText))</text>
        """

        if hasNetworks {
            svg += networkLogosSection(networks: networks, fill: fg)
        }

        if hasRoutes {
            svg += routesBadgesSection(routes: routes)
        }

        svg += """
          <rect x="50" y="\(descriptionStartY)" width="980" height="\(descriptionHeight)" rx="30" fill="#F7FAFC"/>
        """

        let textStartY = descriptionStartY + Int((descriptionHeight - textHeight) / 2) + descriptionFontSize
        svg += multilineDescription(lines: descLines, centerX: 540, startY: textStartY, fontSize: descriptionFontSize)

        svg += footerSection(showQRCode: config.showQRCode, uniqueId: uniqueId)
        svg += "</svg>"

        return svg
    }

    private static func networkLogosSection(networks: [EnrichedNetwork], fill: String) -> String {
        let count = max(1, networks.count)
        let spacing = 12
        let padding = 18
        let maxRowWidth = 920
        let logoWidth = min(220, max(100, (maxRowWidth - padding * 2 - spacing * (count - 1)) / count))
        let logoHeight = 52
        let totalWidth = count * logoWidth + max(0, count - 1) * spacing + padding * 2
        let totalHeight = logoHeight + padding * 2
        let startX = 1080 - totalWidth - 24
        let startY = Int(200 - CGFloat(totalHeight) / 3)

        var block = """
          <rect x="\(startX)" y="\(startY)" width="\(totalWidth)" height="\(totalHeight)" rx="15" fill="#FFFFFF"/>
        """
        for (index, net) in networks.enumerated() {
            let x = startX + padding + index * (logoWidth + spacing)
            let y = startY + padding
            if let href = net.logoDataUrl, !href.isEmpty {
                block += """
                  <image x="\(x)" y="\(y)" width="\(logoWidth)" height="\(logoHeight)" href="\(href)" preserveAspectRatio="xMidYMid meet"/>
                """
            } else {
                block += """
                  <text x="\(x + logoWidth / 2)" y="\(y + logoHeight / 2 + 8)" text-anchor="middle" font-family="-apple-system, Helvetica, Arial, sans-serif" font-size="18" font-weight="bold" fill="\(fill)">\(escapeXml(net.networkName))</text>
                """
            }
        }
        return block
    }

    private static func routesBadgesSection(routes: [EnrichedRoute]) -> String {
        struct Badge { let text: String; let width: Int; let bg: String; let fg: String }
        let badges = routes.map { r -> Badge in
            let len = r.shortName.count
            let w = max(60, 40 + len * 15)
            let fg = badgeTextColor(backgroundHex: r.color, storedTextHex: r.textColor)
            return Badge(text: r.shortName, width: w, bg: r.color, fg: fg)
        }
        let maxLine = 950
        let spacing = 10
        var lines: [[Badge]] = []
        var current: [Badge] = []
        var currentW = 0
        for b in badges {
            if currentW + b.width > maxLine && !current.isEmpty {
                lines.append(current)
                current = [b]
                currentW = b.width
            } else {
                current.append(b)
                currentW += b.width + (current.count > 1 ? spacing : 0)
            }
        }
        if !current.isEmpty { lines.append(current) }

        var result = """
          <g transform="translate(0, 220)">
            <text x="540" y="25" text-anchor="middle" font-family="-apple-system, Helvetica, Arial, sans-serif" font-size="18" fill="#6B7280" font-weight="bold">LIGNES CONCERNÉES</text>
        """
        for (lineIndex, line) in lines.enumerated() {
            let lineWidth = line.reduce(-spacing) { $0 + $1.width + spacing }
            var x = 540 - lineWidth / 2
            let y = 45 + lineIndex * 50
            for b in line {
                result += """
                  <g transform="translate(\(x), \(y))">
                    <rect width="\(b.width)" height="40" rx="8" fill="#\(b.bg)"/>
                    <text x="\(b.width / 2)" y="27" text-anchor="middle" font-family="-apple-system, Helvetica, Arial, sans-serif" font-weight="bold" font-size="20" fill="#\(b.fg)">\(escapeXml(b.text))</text>
                  </g>
                """
                x += b.width + spacing
            }
        }
        result += "</g>"
        return result
    }

    private static func footerSection(showQRCode: Bool, uniqueId: String) -> String {
        var block = """
          <g transform="translate(0, 898)">
            \(InfoImageBundledAssets.busConnectLogoFooterFragment())
        """
        if showQRCode {
            block += InfoImageBundledAssets.qrCodeFooterFragment()
        }
        block += """
          </g>
          <text x="50" y="1052" text-anchor="start" font-family="-apple-system, Helvetica, Arial, sans-serif" font-weight="normal" font-size="12" fill="#1A202C">ID: \(uniqueId)</text>
        """
        return block
    }

    private static func routesSectionHeight(_ routes: [EnrichedRoute]) -> Int {
        guard !routes.isEmpty else { return 0 }
        let widths = routes.map { max(60, 40 + $0.shortName.count * 15) }
        var lines = 1
        var w = 0
        for width in widths {
            if w + width > 950 && w > 0 { lines += 1; w = width } else { w += width + 10 }
        }
        return 45 + lines * 50
    }

    private static func calculateTitleFontSize(_ text: String) -> Int {
        guard !text.isEmpty else { return 72 }
        let estimated = text.count * 46
        if estimated <= 900 { return 72 }
        return max(32, Int(72.0 * 900.0 / Double(estimated)))
    }

    private struct DescriptionLayout {
        let fontSize: Int
        let lines: [String]
    }

    private static func descriptionLayout(
        text: String,
        maxWidth: Int,
        maxBoxHeight: CGFloat,
        maxLines: Int
    ) -> DescriptionLayout {
        var fontSize = 32
        let minFontSize = 18
        while fontSize >= minFontSize {
            let lines = calculateLines(text, maxWidth: maxWidth, fontSize: fontSize)
            let lineHeight = CGFloat(fontSize) * 1.5
            let textHeight = CGFloat(lines.count) * lineHeight + 60
            if lines.count <= maxLines, textHeight <= maxBoxHeight {
                return DescriptionLayout(fontSize: fontSize, lines: lines)
            }
            fontSize -= 2
        }
        let lines = calculateLines(text, maxWidth: maxWidth, fontSize: minFontSize)
        return DescriptionLayout(fontSize: minFontSize, lines: Array(lines.prefix(maxLines)))
    }

    private static func calculateLines(_ text: String, maxWidth: Int, fontSize: Int) -> [String] {
        guard !text.isEmpty else { return [] }
        let maxChars = max(10, maxWidth / Int(Double(fontSize) * 0.55))
        var lines: [String] = []
        let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, paragraph) in paragraphs.enumerated() {
            if paragraph.isEmpty {
                if index < paragraphs.count - 1 { lines.append("") }
                continue
            }
            lines.append(contentsOf: wrapWords(String(paragraph), maxChars: maxChars))
        }
        return lines
    }

    private static func wrapWords(_ paragraph: String, maxChars: Int) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in paragraph.split(separator: " ") {
            let w = String(word)
            let test = current.isEmpty ? w : "\(current) \(w)"
            if test.count <= maxChars {
                current = test
            } else {
                if !current.isEmpty { lines.append(current) }
                current = w.count > maxChars ? String(w.prefix(maxChars)) : w
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    private static func multilineDescription(lines: [String], centerX: Int, startY: Int, fontSize: Int) -> String {
        let lh = Int(Double(fontSize) * 1.5)
        return lines.enumerated().map { i, line in
            let y = startY + i * lh
            if line.isEmpty {
                return ""
            }
            if line.contains("**") {
                return boldLine(line, x: centerX, y: y, fontSize: fontSize)
            }
            return """
              <text x="\(centerX)" y="\(y)" text-anchor="middle" class="description">\(escapeXml(line.replacingOccurrences(of: "**", with: "")))</text>
            """
        }.joined()
    }

    private static func boldLine(_ line: String, x: Int, y: Int, fontSize: Int) -> String {
        var segments: [(String, Bool)] = []
        var bold = false
        var buf = ""
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "*", line.index(after: i) < line.endIndex, line[line.index(after: i)] == "*" {
                if !buf.isEmpty { segments.append((buf, bold)); buf = "" }
                bold.toggle()
                i = line.index(i, offsetBy: 2)
            } else {
                buf.append(line[i])
                i = line.index(after: i)
            }
        }
        if !buf.isEmpty { segments.append((buf, bold)) }
        let tspans = segments.map {
            "<tspan font-weight=\"\($0.1 ? "bold" : "normal")\">\(escapeXml($0.0))</tspan>"
        }.joined()
        return """
          <text x="\(x)" y="\(y)" text-anchor="middle" class="description">\(tspans)</text>
        """
    }

    /// ID stable pour l’aperçu (évite de recharger le WebView en boucle).
    static func stablePreviewId(config: InfoImageFormConfig) -> String {
        let seed = "\(config.title)|\(config.dateText)|\(config.description.prefix(80))"
        let h = abs(seed.hashValue)
        return "BC-\(String(h, radix: 36).uppercased())"
    }

    static func exportUniqueId() -> String {
        "BC-\(String(Int(Date().timeIntervalSince1970), radix: 36).uppercased())"
    }

    private static func escapeXml(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Texte lisible sur le fond du badge (ignore `route_text_color` s'il manque de contraste).
    static func badgeTextColor(backgroundHex: String, storedTextHex: String?) -> String {
        let bg = normalizeHex(backgroundHex)
        guard let stored = storedTextHex.map({ normalizeHex($0) }), !stored.isEmpty else {
            return contrastTextColor(hex: bg)
        }
        guard let bgBright = colorBrightness(bg), let textBright = colorBrightness(stored) else {
            return contrastTextColor(hex: bg)
        }
        // Fond et texte trop proches (ex. noir sur noir) → recalcul automatique
        if abs(bgBright - textBright) < 85 {
            return contrastTextColor(hex: bg)
        }
        return stored
    }

    static func contrastTextColor(hex: String) -> String {
        let c = normalizeHex(hex)
        guard let brightness = colorBrightness(c) else { return "FFFFFF" }
        return brightness > 128 ? "000000" : "FFFFFF"
    }

    private static func normalizeHex(_ hex: String) -> String {
        hex.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func colorBrightness(_ hex: String) -> Int? {
        let c = normalizeHex(hex)
        guard c.count >= 6,
              let r = Int(c.prefix(2), radix: 16),
              let g = Int(c.dropFirst(2).prefix(2), radix: 16),
              let b = Int(c.dropFirst(4).prefix(2), radix: 16) else { return nil }
        return (r * 299 + g * 587 + b * 114) / 1000
    }
}

// MARK: - Miniature image sauvegardée (URL + repli SVG)

struct InfoImageSavedThumbnail: View {
    let record: InfoImageSavedRecord
    @State private var image: UIImage?
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if loadFailed {
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: record.id) {
            guard image == nil, !loadFailed else { return }
            if let urlString = record.imageUrl,
               let url = URL(string: urlString),
               let loaded = await Self.loadRemoteImage(from: url) {
                image = loaded
            } else {
                loadFailed = true
            }
        }
    }

    private static func loadRemoteImage(from url: URL) async -> UIImage? {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode),
              let img = UIImage(data: data) else { return nil }
        return img
    }
}

// MARK: - Aperçu Web (SVG dans la hiérarchie de vues)

struct InfoImageSVGWebView: UIViewRepresentable {
    let svg: String

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.isOpaque = true
        webView.backgroundColor = .white
        let scroll = webView.scrollView
        scroll.isScrollEnabled = false
        scroll.bounces = false
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.zoomScale = 1
        scroll.contentInsetAdjustmentBehavior = .never
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard !svg.isEmpty else { return }
        let html = InfoImagePNGRenderer.previewHTMLDocument(for: svg)
        if context.coordinator.lastSVG != svg {
            context.coordinator.lastSVG = svg
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastSVG = ""
    }
}

// MARK: - PNG (WKWebView attaché à la fenêtre)

@MainActor
enum InfoImagePNGRenderer {
    static func renderPNG(from svg: String, size: CGSize = CGSize(width: 1080, height: 1080)) async -> Data? {
        guard let image = await renderImage(from: svg, size: size) else { return nil }
        return image.pngData()
    }

    /// HTML pour l’aperçu à l’écran (responsive, sans zoom).
    static func previewHTMLDocument(for svg: String) -> String {
        """
        <!DOCTYPE html><html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        html, body { width: 100%; background: #fff; overflow: hidden; }
        #wrap { width: 100%; line-height: 0; }
        #wrap > svg { width: 100% !important; height: auto !important; display: block; }
        </style></head>
        <body><div id="wrap">\(svg)</div></body></html>
        """
    }

    /// HTML pour export PNG (1080×1080 exact, sans marge ni centrage flex).
    static func htmlDocument(for svg: String) -> String {
        """
        <!DOCTYPE html><html><head>
        <meta charset="utf-8">
        <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        html, body {
          width: 1080px; height: 1080px;
          overflow: hidden;
          background: #fff;
          position: relative;
        }
        svg {
          position: absolute;
          top: 0; left: 0;
          width: 1080px; height: 1080px;
          display: block;
        }
        </style></head>
        <body>\(svg)</body></html>
        """
    }

    private static let exportSnapshotJS = """
    (function() {
      document.documentElement.style.margin = '0';
      document.body.style.margin = '0';
      var s = document.querySelector('svg');
      if (s) {
        s.setAttribute('width', '1080');
        s.setAttribute('height', '1080');
        s.style.width = '1080px';
        s.style.height = '1080px';
        s.style.display = 'block';
        s.style.margin = '0';
      }
      window.scrollTo(0, 0);
    })();
    """

    static func renderImage(from svg: String, size: CGSize = CGSize(width: 1080, height: 1080)) async -> UIImage? {
        guard !svg.isEmpty else { return nil }
        guard let window = keyWindow() else { return nil }

        return await withCheckedContinuation { continuation in
            let host = UIView(frame: CGRect(x: -size.width - 50, y: 0, width: size.width, height: size.height))
            host.backgroundColor = .white
            host.isOpaque = true
            window.addSubview(host)

            let webConfig = WKWebViewConfiguration()
            webConfig.suppressesIncrementalRendering = true
            let webView = WKWebView(frame: host.bounds, configuration: webConfig)
            webView.isOpaque = true
            webView.backgroundColor = .white
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            webView.scrollView.contentInset = .zero
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.minimumZoomScale = 1
            webView.scrollView.maximumZoomScale = 1
            host.addSubview(webView)

            final class SnapshotDelegate: NSObject, WKNavigationDelegate {
                let host: UIView
                let webView: WKWebView
                let continuation: CheckedContinuation<UIImage?, Never>
                var done = false

                init(host: UIView, webView: WKWebView, continuation: CheckedContinuation<UIImage?, Never>) {
                    self.host = host
                    self.webView = webView
                    self.continuation = continuation
                }

                func finish(_ image: UIImage?) {
                    guard !done else { return }
                    done = true
                    host.removeFromSuperview()
                    continuation.resume(returning: image)
                }

                func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                    webView.evaluateJavaScript(InfoImagePNGRenderer.exportSnapshotJS) { _, _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                            let config = WKSnapshotConfiguration()
                            config.rect = CGRect(x: 0, y: 0, width: 1080, height: 1080)
                            if #available(iOS 13.0, *) {
                                config.afterScreenUpdates = true
                            }
                            webView.takeSnapshot(with: config) { image, _ in
                                self.finish(InfoImagePNGRenderer.normalizedExportImage(image))
                            }
                        }
                    }
                }

                func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
                    finish(nil)
                }
            }

            let delegate = SnapshotDelegate(host: host, webView: webView, continuation: continuation)
            objc_setAssociatedObject(webView, &snapshotDelegateKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            webView.navigationDelegate = delegate
            webView.loadHTMLString(htmlDocument(for: svg), baseURL: nil)

            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                delegate.finish(nil)
            }
        }
    }

    private static let exportSize = CGSize(width: 1080, height: 1080)

    static func normalizedExportImage(_ image: UIImage?) -> UIImage? {
        guard let image else { return nil }
        let target = exportSize
        guard image.size.width != target.width || image.size.height != target.height else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }
}

private var snapshotDelegateKey: UInt8 = 0

// MARK: - API Supabase

enum InfoImageAPI {
    static func fetchNetworks() async -> [InfoImageNetworkOption] {
        struct Row: Decodable {
            let networkId: String
            let networkName: String
        }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            select: "network_id,network_name",
            order: "network_name"
        )) ?? []
        return rows.map {
            InfoImageNetworkOption(networkId: $0.networkId, networkName: $0.networkName, logoUrl: nil)
        }
    }

    static func fetchRoutes(networkIds: [String]) async -> [InfoImageRouteOption] {
        guard !networkIds.isEmpty else { return [] }
        struct Row: Decodable {
            let routeId: String
            let networkId: String
            let routeShortName: String?
            let routeColor: String?
            let routeTextColor: String?
        }
        var rows: [Row] = []
        for networkId in Set(networkIds) {
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    rows += try await GTFSAppDataService.shared.routes(networkId: networkId).map {
                        Row(routeId: $0.routeId, networkId: networkId, routeShortName: $0.routeShortName,
                            routeColor: $0.routeColor, routeTextColor: $0.routeTextColor)
                    }
                } else {
                    let legacy: [Row] = try await SupabaseService.shared.fetch(
                        from: "routes", query: ["network_id": "eq.\(networkId)"],
                        select: "route_id,network_id,route_short_name,route_color,route_text_color",
                        order: "route_short_name"
                    )
                    rows += legacy
                }
            } catch { continue }
        }
        rows.sort { ($0.routeShortName ?? $0.routeId).localizedStandardCompare($1.routeShortName ?? $1.routeId) == .orderedAscending }
        return rows.map {
            InfoImageRouteOption(
                routeId: $0.routeId,
                networkId: $0.networkId,
                shortName: $0.routeShortName ?? $0.routeId,
                color: ($0.routeColor ?? "CCCCCC").replacingOccurrences(of: "#", with: ""),
                textColor: InfoImageSVGGenerator.badgeTextColor(
                    backgroundHex: $0.routeColor ?? "CCCCCC",
                    storedTextHex: $0.routeTextColor
                )
            )
        }
    }

    static func fetchSavedImages() async -> [InfoImageSavedRecord] {
        (try? await SupabaseService.shared.fetch(
            from: "info_images",
            select: "id,title,date_text,description,image_url,svg_data,config,created_at",
            order: "created_at.desc",
            limit: 30
        )) ?? []
    }

    static func deleteImage(id: String) async throws {
        try await SupabaseService.shared.delete(from: "info_images", query: ["id": "eq.\(id)"])
    }

    static func saveImage(
        config: InfoImageFormConfig,
        svg: String,
        pngData: Data,
        userId: String
    ) async throws -> InfoImageSavedRecord {
        let filename = "info-\(Int(Date().timeIntervalSince1970)).png"
        let imageUrl = try await SupabaseService.shared.uploadInfoImage(pngData: pngData, filename: filename)

        struct InsertBody: Encodable {
            let title: String
            let date_text: String
            let description: String
            let image_url: String
            let svg_data: String
            let created_by: String
            let config: InfoImageFormConfig
        }
        let body = InsertBody(
            title: config.title,
            date_text: config.dateText,
            description: config.description,
            image_url: imageUrl,
            svg_data: svg,
            created_by: userId,
            config: config
        )
        try await SupabaseService.shared.insert(into: "info_images", values: body)

        let rows: [InfoImageSavedRecord] = try await SupabaseService.shared.fetch(
            from: "info_images",
            query: ["image_url": "eq.\(imageUrl)"],
            select: "id,title,date_text,description,image_url,svg_data,config,created_at",
            limit: 1
        )
        guard let row = rows.first else {
            throw NSError(domain: "InfoImage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Image enregistrée introuvable"])
        }
        return row
    }

    static func enrichAndGenerate(
        config: InfoImageFormConfig,
        networks: [InfoImageNetworkOption],
        routes: [InfoImageRouteOption],
        uniqueId: String? = nil
    ) -> String {
        let selectedNets = networks.filter { config.selectedNetworkIds.contains($0.networkId) }
        let enriched = selectedNets.map {
            InfoImageSVGGenerator.EnrichedNetwork(
                networkId: $0.networkId,
                networkName: $0.networkName,
                logoDataUrl: InfoImageBundledAssets.networkLogoDataURL(networkId: $0.networkId)
            )
        }
        let selectedRoutes = routes.filter { config.selectedRouteKeys.contains($0.id) }
        let routeModels = selectedRoutes.map {
            InfoImageSVGGenerator.EnrichedRoute(
                shortName: $0.shortName,
                color: $0.color,
                textColor: $0.textColor
            )
        }
        return InfoImageSVGGenerator.generate(
            config: config,
            networks: enriched,
            routes: routeModels,
            uniqueId: uniqueId
        )
    }
}
