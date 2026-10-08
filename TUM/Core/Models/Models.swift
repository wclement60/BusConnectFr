import Foundation
import SwiftUI
import CoreLocation
import CryptoKit

// MARK: - Network (réseau de transport)

struct BusNetwork: Identifiable, Decodable, Hashable {
    var id: String { networkId }
    let networkId: String
    let networkName: String
    let networkDescription: String?
    let region: String?
    /// URL publique Supabase Storage (`networks.logo_url`), sauf secours raster pour les SVG.
    let logoUrl: String?

    // Enrichi après join avec agency — exclus du décodage JSON
    var agencyName: String = "Inconnu"
    var networkType: String? = nil

    var logoURL: URL? {
        if let remote = Self.remoteLogoURL(from: logoUrl) {
            RemoteLogoRegistry.register(networkId: networkId, url: remote)
        }
        return Self.logoURL(for: networkId)
    }

    var regionDisplay: String { region ?? "Autres" }

    var regionLogoURL: URL? {
        LocalLogoResolver.regionLogoURL(for: regionDisplay)
    }

    static func regionLogoURL(for regionName: String) -> URL? {
        LocalLogoResolver.regionLogoURL(for: regionName)
    }

    static func logoURL(for networkId: String) -> URL? {
        let bundled = LocalLogoResolver.networkLogoURL(for: networkId)
        if let registered = RemoteLogoRegistry.url(for: networkId) {
            // Les SVG vectoriels (LE MET notamment) ne sont pas décodés par
            // UIImage. Préférer leur version raster embarquée, aussi dans le widget.
            if registered.pathExtension.lowercased() == "svg",
               let bundled, bundled.pathExtension.lowercased() != "svg" {
                return bundled
            }
            return registered
        }
        return bundled
    }

    static func remoteLogoURL(from raw: String?) -> URL? {
        guard
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    enum CodingKeys: String, CodingKey {
        case networkId, networkName, networkDescription, region, logoUrl
    }
}

/// Cache des `logo_url` distants — mémoire + App Group (lu par le widget).
enum RemoteLogoRegistry {
    private static let lock = NSLock()
    private static var map: [String: URL] = [:]
    private static var didLoadFromDisk = false

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: AppGroupConstants.suiteName)
    }

    static func register(networkId: String, url: URL?) {
        let key = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url else { return }
        lock.lock()
        defer { lock.unlock() }
        loadFromDiskIfNeededLocked()
        map[key] = url
        map[key.lowercased()] = url
        persistLocked()
    }

    static func register(networks: [BusNetwork]) {
        lock.lock()
        loadFromDiskIfNeededLocked()
        for network in networks {
            guard
                let remote = BusNetwork.remoteLogoURL(from: network.logoUrl)
            else { continue }
            let key = network.networkId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            map[key] = remote
            map[key.lowercased()] = remote
        }
        persistLocked()
        lock.unlock()
    }

    static func url(for networkId: String) -> URL? {
        let key = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        loadFromDiskIfNeededLocked()
        return map[key] ?? map[key.lowercased()]
    }

    private static func loadFromDiskIfNeededLocked() {
        guard !didLoadFromDisk else { return }
        didLoadFromDisk = true
        guard
            let stored = defaults?.dictionary(forKey: AppGroupConstants.networkLogoURLsKey)
                as? [String: String]
        else { return }
        for (id, raw) in stored {
            guard let url = BusNetwork.remoteLogoURL(from: raw) else { continue }
            let key = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            map[key] = url
            map[key.lowercased()] = url
        }
    }

    private static func persistLocked() {
        var payload: [String: String] = [:]
        for (key, url) in map {
            payload[key] = url.absoluteString
        }
        defaults?.set(payload, forKey: AppGroupConstants.networkLogoURLsKey)
    }
}

private enum LocalLogoResolver {
    private static let fileManager = FileManager.default
    // SVG traité en premier, PNG en dernier → PNG prend la priorité quand les deux existent
    // (iOS 16 ne sait pas décoder un SVG brut via AsyncImage/UIImage(data:))
    private static let preferredExtensions = ["svg", "webp", "jpeg", "jpg", "png"]

    static let networkIndex: [String: URL] = buildIndex(inSubdirectory: "Logos/networks")
    static let regionIndex: [String: URL] = buildIndex(inSubdirectory: "Logos/regions")

    static func networkLogoURL(for networkId: String) -> URL? {
        let key = normalizedKey(networkId)
        return networkIndex[key]
    }

    static func regionLogoURL(for regionName: String) -> URL? {
        guard regionName != "Autres" else { return nil }
        let key = normalizedKey(regionName)
        return regionIndex[key]
    }

    private static func buildIndex(inSubdirectory subdirectory: String) -> [String: URL] {
        guard
            let baseURL = Bundle.main.resourceURL?.appendingPathComponent(subdirectory, isDirectory: true),
            let names = try? fileManager.contentsOfDirectory(atPath: baseURL.path).sorted()
        else {
            return [:]
        }

        var indexed: [String: URL] = [:]
        for ext in preferredExtensions {
            for name in names where name.lowercased().hasSuffix(".\(ext)") {
                let basename = ((name as NSString).deletingPathExtension)
                guard !isDarkVariant(basename) else { continue }
                let key = normalizedKey(basename)
                guard !key.isEmpty else { continue }
                let url = baseURL.appendingPathComponent(name)

                // Les clés directes écrasent toujours les entrées issues de variantes strippées
                // (ex: "axo.png" doit prendre la priorité sur la clé "axo" créée par "axo (1).png")
                indexed[key] = url
                indexed[compactKey(key)] = url

                // Variantes utiles: "sankeo-2" -> "sankeo", "trio-3" -> "trio"
                // First-wins seulement : si une correspondance directe existe déjà, elle prime
                let stripped = key.replacingOccurrences(
                    of: "-(dark|\\d+)$",
                    with: "",
                    options: .regularExpression
                )
                if !stripped.isEmpty, stripped != key {
                    insert(url: url, forKey: stripped, into: &indexed)
                    insert(url: url, forKey: compactKey(stripped), into: &indexed)
                }
            }
        }
        return indexed
    }

    private static func insert(url: URL, forKey key: String, into index: inout [String: URL]) {
        guard !key.isEmpty, index[key] == nil else { return }
        index[key] = url
    }

    private static func normalizedKey(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: "&", with: "et")
            .replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "-{2,}", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func compactKey(_ value: String) -> String {
        value.replacingOccurrences(of: "-", with: "")
    }

    private static func isDarkVariant(_ basename: String) -> Bool {
        let normalized = normalizedKey(basename)
        return normalized.hasSuffix("-dark")
    }
}

// MARK: - Logo file loader (PNG/JPEG + PNG embarqué dans les SVG du bundle + HTTP)

enum LogoFileLoader {
    private static let embeddedRasterPattern = try? NSRegularExpression(
        pattern: "data:image/(?:png|jpe?g|webp);base64,([A-Za-z0-9+/=]+)",
        options: .caseInsensitive
    )
    private static let decodedCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 256
        return cache
    }()
    private static let displayReadyCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 512
        return cache
    }()

    /// Facteur de sur-échantillonnage avant affichage (meilleur downscale dans SwiftUI).
    private static let displaySupersampleFactor: CGFloat = 2

    private static func cacheKey(for url: URL) -> NSString {
        (url.isFileURL ? url.path : url.absoluteString) as NSString
    }

    private static var diskCacheDirectory: URL? {
        let base =
            FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        guard let base else { return nil }
        let dir = base.appendingPathComponent("network-logos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func diskCacheFileURL(for remoteURL: URL) -> URL? {
        guard let dir = diskCacheDirectory else { return nil }
        // SHA-256 complet — NE PAS tronquer un base64 du préfixe URL :
        // toutes les URLs Storage partagent le même début → collision (tous les
        // logos devenaient le premier téléchargé, souvent evolity).
        let digest = SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        var ext = remoteURL.pathExtension.lowercased()
        if ext.isEmpty || ext.count > 5 {
            // pathExtension ignore parfois la query (?v=…) ; reprendre le path.
            ext = (remoteURL.path as NSString).pathExtension.lowercased()
        }
        if ext.isEmpty || ext.count > 5 { ext = "png" }
        return dir.appendingPathComponent("\(digest).\(ext)")
    }

    /// Vide le cache disque des logos distants (après correction de collision).
    static func clearRemoteDiskCache() {
        guard let dir = diskCacheDirectory else { return }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        decodedCache.removeAllObjects()
        displayReadyCache.removeAllObjects()
    }

    /// Précharge les logos http(s) dans le cache App Group (app + widget).
    static func prefetchRemoteLogos(_ urls: [URL]) async {
        let remote = urls.filter { !$0.isFileURL }
        guard !remote.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var inFlight = 0
            for url in remote {
                if inFlight >= 6 {
                    await group.next()
                    inFlight -= 1
                }
                inFlight += 1
                group.addTask {
                    _ = await ensureRemoteCached(url)
                }
            }
        }
    }

    /// Fichier local déjà téléchargé pour une URL distante (sync, widget-friendly).
    static func cachedRemoteFileURL(for remoteURL: URL) -> URL? {
        guard !remoteURL.isFileURL,
              let fileURL = diskCacheFileURL(for: remoteURL),
              FileManager.default.fileExists(atPath: fileURL.path)
        else { return nil }
        return fileURL
    }

    /// Télécharge et met en cache disque (App Group) une URL http(s).
    @discardableResult
    static func ensureRemoteCached(_ remoteURL: URL) async -> URL? {
        if remoteURL.isFileURL { return remoteURL }
        if let cached = cachedRemoteFileURL(for: remoteURL) { return cached }
        guard let dest = diskCacheFileURL(for: remoteURL) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: remoteURL)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  !data.isEmpty
            else { return nil }
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    /// Lookup mémoire uniquement (aucun I/O) — utile au recyclage LazyVStack.
    static func cachedDecodedImage(from url: URL?) -> UIImage? {
        guard let url else { return nil }
        return decodedCache.object(forKey: cacheKey(for: url))
    }

    static func uiImage(from url: URL?) -> UIImage? {
        guard let url else { return nil }
        let key = cacheKey(for: url)
        if let cached = decodedCache.object(forKey: key) {
            return cached
        }
        let image: UIImage?
        if url.isFileURL {
            image = uiImageFromFile(url)
        } else if let local = cachedRemoteFileURL(for: url) {
            image = uiImageFromFile(local)
        } else if let data = try? Data(contentsOf: url), let remote = UIImage(data: data) {
            // Sync fallback (widget / warm path) — préférer ensureRemoteCached en async.
            if let dest = diskCacheFileURL(for: url) {
                try? data.write(to: dest, options: .atomic)
            }
            image = remote
        } else {
            image = nil
        }
        if let image {
            decodedCache.setObject(image, forKey: key)
        }
        return image
    }

    private static func displayReadyCacheKey(
        url: URL,
        maxPointSize: CGFloat,
        displayScale: CGFloat,
        darkMode: Bool
    ) -> NSString {
        "\(cacheKey(for: url))|\(Int(maxPointSize * 10))|\(displayScale)|\(darkMode ? 1 : 0)" as NSString
    }

    /// Retourne l’image déjà préparée si présente en cache (lookup synchrone, sans I/O).
    static func cachedDisplayReadyImage(
        from url: URL?,
        maxPointSize: CGFloat,
        displayScale: CGFloat,
        darkMode: Bool
    ) -> UIImage? {
        guard let url else { return nil }
        let cacheKey = displayReadyCacheKey(
            url: url,
            maxPointSize: maxPointSize,
            displayScale: displayScale,
            darkMode: darkMode
        )
        return displayReadyCache.object(forKey: cacheKey)
    }

    /// Image prête à l’affichage (taille adaptée + mode sombre optionnel).
    static func displayReadyImage(
        from url: URL?,
        maxPointSize: CGFloat,
        displayScale: CGFloat,
        darkMode: Bool
    ) -> UIImage? {
        guard let url, let source = uiImage(from: url) else { return nil }
        let cacheKey = displayReadyCacheKey(
            url: url,
            maxPointSize: maxPointSize,
            displayScale: displayScale,
            darkMode: darkMode
        )
        if let cached = displayReadyCache.object(forKey: cacheKey) {
            return cached
        }

        let resampled = source.resampledForLogoDisplay(
            maxPointSize: maxPointSize,
            scale: displayScale,
            supersample: displaySupersampleFactor
        )
        let result: UIImage
        if darkMode {
            result = preparedForDarkMode(resampled, cacheKey: nil)
        } else {
            result = resampled.withRenderingMode(.alwaysOriginal)
        }
        displayReadyCache.setObject(result, forKey: cacheKey)
        return result
    }

    private static func uiImageFromFile(_ url: URL) -> UIImage? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "webp":
            return UIImage(contentsOfFile: url.path)
        case "svg":
            return uiImageFromSVGFile(url)
        default:
            return UIImage(contentsOfFile: url.path)
        }
    }

    private static func uiImageFromSVGFile(_ url: URL) -> UIImage? {
        guard
            let xml = try? String(contentsOf: url, encoding: .utf8),
            let regex = embeddedRasterPattern
        else { return nil }

        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        guard
            let match = regex.firstMatch(in: xml, options: [], range: range),
            match.numberOfRanges > 1,
            let payloadRange = Range(match.range(at: 1), in: xml)
        else { return nil }

        let base64 = String(xml[payloadRange])
        guard let data = Data(base64Encoded: base64) else { return nil }
        return UIImage(data: data)
    }

    private static let preparedDarkLogoCache = NSCache<NSString, UIImage>()

    /// Logo blanc en mode sombre : retire le fond clair du carré puis template.
    static func preparedForDarkMode(_ image: UIImage, cacheKey: String?) -> UIImage {
        if let cacheKey, let cached = preparedDarkLogoCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        let cleared = image.knockingOutLightBackground() ?? image
        let result = cleared.withRenderingMode(.alwaysTemplate)
        if let cacheKey {
            preparedDarkLogoCache.setObject(result, forKey: cacheKey as NSString)
        }
        return result
    }
}

extension UIImage {
    /// Pixels très clairs (fond blanc des PNG carrés) → transparents pour éviter un carré blanc en mode sombre.
    func knockingOutLightBackground(threshold: CGFloat = 0.92) -> UIImage? {
        guard let cgImage = cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        let byteCount = bytesPerRow * height
        var pixels = [UInt8](repeating: 0, count: byteCount)

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let cutoff = UInt8(max(0, min(255, Int(threshold * 255))))
        for offset in stride(from: 0, to: byteCount, by: bytesPerPixel) {
            let r = pixels[offset]
            let g = pixels[offset + 1]
            let b = pixels[offset + 2]
            if r >= cutoff, g >= cutoff, b >= cutoff {
                pixels[offset] = 0
                pixels[offset + 1] = 0
                pixels[offset + 2] = 0
                pixels[offset + 3] = 0
            }
        }

        guard
            let output = context.makeImage()
        else { return nil }

        return UIImage(cgImage: output, scale: scale, orientation: imageOrientation)
    }

    /// Réduit proprement les grosses images (PNG embarqués dans les SVG) avant affichage en petit.
    func resampledForLogoDisplay(
        maxPointSize: CGFloat,
        scale: CGFloat,
        supersample: CGFloat = 2
    ) -> UIImage {
        guard let cgImage = cgImage else { return self }
        let maxPixel = max(cgImage.width, cgImage.height)
        let targetPixel = max(
            32,
            Int(ceil(maxPointSize * scale * supersample))
        )

        guard maxPixel > targetPixel else { return self }

        if let lanczos = downscaledWithLanczos(maxPixel: targetPixel) {
            return lanczos
        }
        return downscaledWithUIKit(maxPixel: targetPixel, scale: scale)
    }

    private func downscaledWithLanczos(maxPixel: Int) -> UIImage? {
        guard let ciImage = CIImage(image: self) else { return nil }
        let extent = ciImage.extent
        let longest = max(extent.width, extent.height)
        guard longest > 0 else { return nil }

        let factor = CGFloat(maxPixel) / longest
        guard let filter = CIFilter(name: "CILanczosScaleTransform") else { return nil }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(factor, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard var output = filter.outputImage else { return nil }

        if factor < 0.45, let sharpen = CIFilter(name: "CISharpenLuminance") {
            sharpen.setValue(output, forKey: kCIInputImageKey)
            sharpen.setValue(0.35, forKey: kCIInputSharpnessKey)
            if let sharpened = sharpen.outputImage {
                output = sharpened
            }
        }

        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgOut = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgOut, scale: scale, orientation: imageOrientation)
    }

    private func downscaledWithUIKit(maxPixel: Int, scale: CGFloat) -> UIImage {
        guard let cgImage = cgImage else { return self }
        let longest = max(cgImage.width, cgImage.height)
        let factor = CGFloat(maxPixel) / CGFloat(longest)
        let newSize = CGSize(
            width: max(1, CGFloat(cgImage.width) * factor),
            height: max(1, CGFloat(cgImage.height) * factor)
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

/// Badge type réseau (Urbain, Interurbain…).
struct NetworkTypeBadge: View {
    enum Style {
        /// Pastille blanche, contour noir, libellé complet.
        case card
        /// Catégorie discrète dans le flux de contenu, adaptée à Dynamic Type.
        case category
        /// Coin de logo — carré coloré + abréviation.
        case logoMark
    }

    let type: String?
    var style: Style = .card
    @Environment(\.colorScheme) private var colorScheme

    private var normalized: String? {
        guard let type else { return nil }
        let t = type.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private var kind: Kind? {
        guard let normalized else { return nil }
        let key = normalized
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        if key == "multimodal" { return nil }
        if key.contains("interurbain") { return .interurbain }
        if key.contains("urbain") { return .urbain }
        return .other(normalized)
    }

    private enum Kind {
        case urbain
        case interurbain
        case other(String)

        var label: String {
            switch self {
            case .urbain: return "URBAIN"
            case .interurbain: return "INTERURBAIN"
            case .other(let raw): return raw.uppercased()
            }
        }

        var categoryLabel: String {
            switch self {
            case .urbain: return "Urbain"
            case .interurbain: return "Interurbain"
            case .other(let raw): return raw
            }
        }

        func textColor(for scheme: ColorScheme) -> Color {
            switch (self, scheme) {
            case (.urbain, .dark): return Color(red: 126 / 255, green: 225 / 255, blue: 206 / 255)
            case (.urbain, _): return Color(red: 15 / 255, green: 100 / 255, blue: 91 / 255)
            case (.interurbain, .dark): return Color(red: 192 / 255, green: 185 / 255, blue: 255 / 255)
            case (.interurbain, _): return Color(red: 70 / 255, green: 62 / 255, blue: 164 / 255)
            case (.other, _): return .secondary
            }
        }

        func backgroundColor(for scheme: ColorScheme) -> Color {
            switch (self, scheme) {
            case (.urbain, .dark): return Color(red: 24 / 255, green: 57 / 255, blue: 51 / 255)
            case (.urbain, _): return Color(red: 230 / 255, green: 246 / 255, blue: 241 / 255)
            case (.interurbain, .dark): return Color(red: 45 / 255, green: 40 / 255, blue: 73 / 255)
            case (.interurbain, _): return Color(red: 239 / 255, green: 237 / 255, blue: 255 / 255)
            case (.other, .dark): return Color(red: 46 / 255, green: 50 / 255, blue: 58 / 255)
            case (.other, _): return Color(red: 242 / 255, green: 244 / 255, blue: 247 / 255)
            }
        }

        var mark: String {
            switch self {
            case .urbain: return "U"
            case .interurbain: return "IU"
            case .other(let raw):
                let letters = raw.filter(\.isLetter)
                if letters.count >= 2 {
                    return String(letters.prefix(2)).uppercased()
                }
                return String(letters.prefix(1)).uppercased()
            }
        }

        var fill: Color {
            switch self {
            case .urbain:
                return Color(red: 14 / 255, green: 116 / 255, blue: 144 / 255) // cyan profond
            case .interurbain:
                return Color(red: 194 / 255, green: 65 / 255, blue: 12 / 255) // ambre brûlé
            case .other:
                return Color(red: 51 / 255, green: 65 / 255, blue: 85 / 255)
            }
        }

        var accessibilityLabel: String {
            switch self {
            case .urbain: return "Réseau urbain"
            case .interurbain: return "Réseau interurbain"
            case .other(let raw): return "Type de réseau \(raw)"
            }
        }
    }

    @ViewBuilder
    var body: some View {
        if let kind {
            switch style {
            case .card:
                Text(kind.label)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.white, in: Rectangle())
                    .overlay(
                        Rectangle()
                            .strokeBorder(Color.black, lineWidth: 1)
                    )
                    .accessibilityLabel(kind.accessibilityLabel)
            case .category:
                Text(kind.categoryLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(kind.textColor(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(kind.backgroundColor(for: colorScheme), in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(kind.accessibilityLabel)
            case .logoMark:
                Text(kind.mark)
                    .font(.system(size: kind.mark.count > 1 ? 8 : 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(kind.fill, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.92), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                    .accessibilityLabel(kind.accessibilityLabel)
            }
        }
    }
}

/// Placeholder animé (shimmer) pendant le chargement d’un logo réseau.
private struct LogoLoadingPlaceholder: View {
    var animated: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    private var showShimmer: Bool {
        animated && !accessibilityReduceMotion
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(.tertiarySystemFill))
            .frame(maxWidth: .infinity)
            .frame(height: 18)
            .overlay {
                if showShimmer {
                    GeometryReader { geo in
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                            shimmerBand(in: geo.size, date: context.date)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .accessibilityHidden(true)
    }

    private func shimmerBand(in size: CGSize, date: Date) -> some View {
        let period = 1.8
        let t = CGFloat(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period)
        let bandW = max(size.width * 0.45, 48)
        let travel = size.width + bandW * 1.6
        let x0 = -bandW + t * travel
        let highlight = colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.72)

        return LinearGradient(
            colors: [.clear, highlight, .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: bandW, height: size.height * 1.4)
        .rotationEffect(.degrees(12))
        .offset(x: x0)
        .blendMode(colorScheme == .dark ? .overlay : .softLight)
    }
}

/// Logo réseau / région : s’adapte à la largeur disponible (logos panoramiques plus lisibles).
struct BundleLogoImage: View {
    let url: URL?
    /// Hauteur max du dessin du logo (le conteneur peut être plus haut via le padding).
    var maxHeight: CGFloat = 40
    var horizontalPadding: CGFloat = 8
    var verticalPadding: CGFloat = 10
    var forceWhiteInDarkMode: Bool = true
    var darkModeOverride: Bool? = nil
    /// Alignement du logo dans sa zone (ex. `.leading` pour coin haut gauche).
    var contentAlignment: Alignment = .center

    @AppStorage("isDarkModeEnabled") private var isDarkModeEnabled = false
    @Environment(\.displayScale) private var displayScale
    @State private var renderedImage: UIImage?
    /// Thème réellement appliqué à `renderedImage` (évite logo blanc si course async).
    @State private var renderedForDarkMode = false
    @State private var isLoading = false

    private var useWhiteStyle: Bool {
        forceWhiteInDarkMode && (darkModeOverride ?? isDarkModeEnabled)
    }

    /// Estimation largeur × hauteur pour le resampling (logos très larges / watermark).
    private var logoPointSize: CGFloat {
        max(maxHeight * 3.2, maxHeight + horizontalPadding * 2, 160)
    }

    /// URL + thème + taille : une seule tâche annulable (plus de course clair/sombre).
    private var loadTaskKey: String {
        let path = url.map { $0.isFileURL ? $0.path : $0.absoluteString } ?? "nil"
        return "\(path)|\(useWhiteStyle)|\(Int(logoPointSize * 10))|\(displayScale)"
    }

    /// Cache synchrone : évite le flash shimmer quand LazyVStack recrée la cellule au scroll.
    private var cachedPreparedImage: UIImage? {
        LogoFileLoader.cachedDisplayReadyImage(
            from: url,
            maxPointSize: logoPointSize,
            displayScale: displayScale,
            darkMode: useWhiteStyle
        )
    }

    private var displayImage: UIImage? {
        renderedImage ?? cachedPreparedImage
    }

    private var displayUsesWhiteStyle: Bool {
        renderedImage != nil ? renderedForDarkMode : useWhiteStyle
    }

    var body: some View {
        Group {
            if let displayImage {
                Image(uiImage: displayImage)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFit()
                    .foregroundStyle(displayUsesWhiteStyle ? Color.white : Color.primary)
            } else {
                LogoLoadingPlaceholder(animated: isLoading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: contentAlignment)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .frame(maxWidth: .infinity, alignment: contentAlignment)
        .task(id: loadTaskKey) {
            await loadRenderedImage()
        }
    }

    @MainActor
    private func applyPrepared(_ image: UIImage?, darkMode: Bool) {
        renderedImage = image
        renderedForDarkMode = darkMode
        isLoading = false
    }

    @MainActor
    private func loadRenderedImage() async {
        let targetDark = useWhiteStyle
        let pointSize = logoPointSize
        let scale = displayScale
        let logoURL = url

        guard logoURL != nil else {
            applyPrepared(nil, darkMode: targetDark)
            return
        }

        // 1) Déjà préparé → affichage immédiat, zéro animation (recyclage scroll).
        if let cached = LogoFileLoader.cachedDisplayReadyImage(
            from: logoURL,
            maxPointSize: pointSize,
            displayScale: scale,
            darkMode: targetDark
        ) {
            applyPrepared(cached, darkMode: targetDark)
            return
        }

        // 2) Déjà décodé en mémoire → préparer synchrone (pas de frame placeholder).
        if LogoFileLoader.cachedDecodedImage(from: logoURL) != nil {
            let prepared = LogoFileLoader.displayReadyImage(
                from: logoURL,
                maxPointSize: pointSize,
                displayScale: scale,
                darkMode: targetDark
            )
            applyPrepared(prepared, darkMode: targetDark)
            return
        }

        // 3) Premier chargement (I/O disque / réseau) uniquement.
        if renderedImage == nil, cachedPreparedImage == nil {
            isLoading = true
        }

        var resolvedURL = logoURL
        if let remote = logoURL, !remote.isFileURL {
            if let cachedFile = LogoFileLoader.cachedRemoteFileURL(for: remote) {
                resolvedURL = cachedFile
            } else if let downloaded = await LogoFileLoader.ensureRemoteCached(remote) {
                resolvedURL = downloaded
            }
        }

        let prepared = await Task.detached(priority: .utility) {
            LogoFileLoader.displayReadyImage(
                from: resolvedURL,
                maxPointSize: pointSize,
                displayScale: scale,
                darkMode: targetDark
            )
        }.value

        guard !Task.isCancelled else { return }
        applyPrepared(prepared, darkMode: targetDark)
    }
}

// MARK: - Agency

struct Agency: Decodable {
    let agencyId: String
    let networkId: String
    let agencyName: String
    let networkType: String?
    /// Identifiant numérique du réseau dans le portail Cityway (ex: 189 pour Corolis Beauvais).
    let networkCode: Int?
    /// Base URL du portail Cityway associé (ex: https://api.oisemob.cityway.fr).
    let citywayBaseUrl: String?
    /// `gtfs` (défaut) ou `cityway` — horaires via API Cityway (aucun réseau actif).
    let scheduleSource: String?

    var usesCitywaySchedule: Bool {
        (scheduleSource ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "cityway"
    }
}

// MARK: - Route (ligne de bus)

struct BusRoute: Identifiable, Decodable, Hashable {
    var id: String { routeId + networkId }
    let routeId: String
    let networkId: String
    let routeShortName: String?
    let routeLongName: String?
    let routeDesc: String?
    let routeType: Int
    let routeColor: String?
    let routeTextColor: String?
    let etat: Int?
    let displayOrder: Int?
    let routeSortOrder: Int?
    /// Original GTFS operator identity, independent of the app's network ID.
    var agencyId: String? = nil
    /// Passenger-facing operator name from the same published GTFS snapshot.
    var agencyName: String? = nil

    var color: Color {
        guard let hex = routeColor, !hex.isEmpty else { return .blue }
        return Color(hex: hex) ?? .blue
    }

    var textColor: Color {
        guard let hex = routeTextColor, !hex.isEmpty else { return .white }
        return Color(hex: hex) ?? .white
    }

    var badgeColor: Color {
        color.darken(by: 0.16)
    }

    var badgeTextColor: Color {
        badgeColor.readableTextColor
    }

    var displayName: String {
        if let short = routeShortName, !short.isEmpty { return short }
        if let long = routeLongName, !long.isEmpty { return long }
        return routeId
    }

    /// `route_type` pour icônes carte (navette / bus / …).
    /// GTFS 715, ou heuristique libellé si le réseau garde un type bus.
    var iconRouteType: Int {
        if routeType == 715 { return 715 }
        let blob = [routeShortName, routeLongName, routeDesc]
            .compactMap { $0 }
            .joined(separator: " ")
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
        if blob.contains("navette") || blob.contains("shuttle")
            || blob.contains("a la demande") || blob.contains("à la demande")
            || blob.contains("tad ") || blob.hasPrefix("tad") || blob.contains(" tad") {
            return 715
        }
        return routeType
    }
}

extension BusRoute {
    init(storageEntry: BusRouteIndexEntry, networkId: String) {
        self.routeId = storageEntry.routeId
        self.networkId = networkId
        self.routeShortName = storageEntry.routeShortName
        self.routeLongName = storageEntry.routeLongName
        self.routeDesc = nil
        self.routeType = storageEntry.routeType
        self.routeColor = storageEntry.routeColor
        self.routeTextColor = storageEntry.routeTextColor
        self.etat = 1
        self.displayOrder = nil
        self.routeSortOrder = nil
    }
}

// MARK: - Route display sorting (LinesView + plan interactif)

enum BusRouteDisplaySort {
    static func isRouteVisible(_ route: BusRoute) -> Bool {
        guard let etat = route.etat else { return true }
        return etat == 1
    }

    static func sortedForDisplay(_ input: [BusRoute]) -> [BusRoute] {
        input.sorted(by: areInIncreasingOrder)
    }

    static func areInIncreasingOrder(_ a: BusRoute, _ b: BusRoute) -> Bool {
        let aOnDemand = a.routeType == 715
        let bOnDemand = b.routeType == 715

        if aOnDemand != bOnDemand {
            return !aOnDemand && bOnDemand
        }

        if aOnDemand && bOnDemand {
            if let etatCmp = compareEtat(a.etat, b.etat) { return etatCmp }
            return compareShortNames(a, b)
        }

        if let etatCmp = compareEtat(a.etat, b.etat) { return etatCmp }

        if let c = compareOptionalOrder(a.displayOrder, b.displayOrder) {
            return c
        }
        if let c = compareOptionalOrder(a.routeSortOrder, b.routeSortOrder) {
            return c
        }

        return compareParsedLineNumbers(
            a.routeShortName ?? a.displayName,
            b.routeShortName ?? b.displayName
        )
    }

    static func compareLineLabels(_ a: String, _ b: String) -> Bool {
        compareParsedLineNumbers(a, b)
    }

    private static func compareEtat(_ a: Int?, _ b: Int?) -> Bool? {
        let av = a ?? 0
        let bv = b ?? 0
        guard av != bv else { return nil }
        return av > bv
    }

    private static func compareShortNames(_ a: BusRoute, _ b: BusRoute) -> Bool {
        let aName = a.routeShortName ?? a.displayName
        let bName = b.routeShortName ?? b.displayName
        return aName.localizedStandardCompare(bName) == .orderedAscending
    }

    /// Même logique que `parseLineNumber` / tri de `LineList.js` (bus-connect).
    private static func compareParsedLineNumbers(_ a: String, _ b: String) -> Bool {
        let pa = parseLineNumber(a)
        let pb = parseLineNumber(b)

        if pa.prefix != pb.prefix {
            if pa.prefix.isEmpty && !pb.prefix.isEmpty { return false }
            if !pa.prefix.isEmpty && pb.prefix.isEmpty { return true }
            return pa.prefix < pb.prefix
        }

        if pa.number != pb.number {
            return pa.number < pb.number
        }

        return pa.original.localizedStandardCompare(pb.original) == .orderedAscending
    }

    private static func compareOptionalOrder(_ a: Int?, _ b: Int?) -> Bool? {
        let aValid = (a ?? 0) != 0
        let bValid = (b ?? 0) != 0
        if aValid || bValid {
            if aValid, bValid { return (a ?? 0) < (b ?? 0) }
            return aValid && !bValid
        }
        return nil
    }

    /// Extrait préfixe + numéro (`^([A-Z]*)(\d+)$`), sinon préfixe vide et numéro max.
    private static func parseLineNumber(_ raw: String) -> (prefix: String, number: Int, original: String) {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = original.uppercased()
        guard !s.isEmpty else { return ("", Int.max, original) }

        if let regex = try? NSRegularExpression(pattern: "^([A-Z]*)(\\d+)$", options: .caseInsensitive),
           let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let prefixRange = Range(match.range(at: 1), in: s),
           let numberRange = Range(match.range(at: 2), in: s),
           let number = Int(s[numberRange]) {
            return (String(s[prefixRange]).uppercased(), number, original)
        }

        return ("", Int.max, original)
    }
}

// MARK: - Network map (RPC get_network_map_data)

struct NetworkMapData: Decodable, Sendable {
    let routes: [NetworkMapRoute]
    let stops: [NetworkMapStop]
    let routeShapes: [NetworkMapRouteShape]
    let shapes: [String: [[Double]]]
}

struct NetworkMapRoute: Decodable, Identifiable, Sendable {
    var id: String { routeId }
    let routeId: String
    let routeShortName: String?
    let routeLongName: String?
    let routeColor: String?
    let routeTextColor: String?
    let routeType: Int?

    var displayName: String {
        if let short = routeShortName, !short.isEmpty { return short }
        if let long = routeLongName, !long.isEmpty { return long }
        return routeId
    }

    var badgeColor: Color {
        (Color(hex: routeColor ?? "") ?? .blue).darken(by: 0.16)
    }
}

struct NetworkMapStop: Decodable, Identifiable, Sendable {
    var id: String { stopId }
    let stopId: String
    let stopName: String
    let stopLat: Double
    let stopLon: Double
    var city: String? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: stopLat, longitude: stopLon)
    }
}

struct NetworkMapRouteShape: Decodable, Sendable {
    let routeId: String
    let shapeIds: [String]
}

// MARK: - Stop (arrêt)

struct BusStop: Identifiable, Decodable, Hashable, Sendable {
    var id: String { stopId + networkId }
    let stopId: String
    let networkId: String
    let stopName: String
    let stopLat: Double
    let stopLon: Double
    let stopCode: String?
    let locationType: Int?
    let parentStation: String?
    var city: String? = nil
}

// MARK: - Trip (course)

struct BusTrip: Identifiable, Decodable {
    var id: String { tripId + networkId }
    let tripId: String
    let networkId: String
    let routeId: String
    let serviceId: String
    let tripHeadsign: String?
    let directionId: Int?
    let shapeId: String?
}

// MARK: - StopTime (horaire à un arrêt)

struct StopTime: Identifiable, Decodable {
    var id: String { tripId + "\(stopSequence)" + networkId }
    let tripId: String
    let networkId: String
    let arrivalTime: String
    let departureTime: String
    let stopId: String
    let stopSequence: Int
    let stopHeadsign: String?

    var departure: Date? {
        StopTime.todayDate(from: departureTime)
    }

    var arrival: Date? {
        StopTime.todayDate(from: arrivalTime)
    }

    private static func todayDate(from timeStr: String) -> Date? {
        let parts = timeStr.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = parts[0] % 24
        comps.minute = parts[1]
        comps.second = parts[2]
        return Calendar.current.date(from: comps)
    }
}

// MARK: - TrafficInfo (info trafic)

struct TrafficInfo: Identifiable, Decodable {
    let id: String
    let networkId: String
    let routeId: String?
    let stopId: String?
    let type: String
    let message: String
    let startDate: String
    let endDate: String
    let active: Bool?
    let createdAt: Date?

    var alertType: AlertKind {
        switch type {
        case "Travaux": return .construction
        case "Arrêt non desservi": return .stopClosed
        default: return .info
        }
    }
}

enum AlertKind {
    case construction, stopClosed, info

    var icon: String {
        switch self {
        case .construction: return "hammer.fill"
        case .stopClosed: return "nosign"
        case .info: return "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .construction: return .orange
        case .stopClosed: return .red
        case .info: return .blue
        }
    }
}

// MARK: - AdminTripNotification

struct TripNotification: Identifiable, Decodable {
    let id: String
    let networkId: String?
    let routeId: String?
    let tripId: String?
    let title: String?
    let message: String
    let type: String?
    let createdAt: Date?
    let isActive: Bool?
}

// MARK: - Favorite (local, UserDefaults)

struct FavoriteNetwork: Identifiable, Hashable {
    var id: String { networkId }
    let networkId: String
    let networkName: String
    let agencyName: String
    let region: String?

    /// Logo distant (Supabase) ; plus de fallback bundle réseaux.
    var logoURL: URL? { BusNetwork.logoURL(for: networkId) }
}

struct FavoriteLine: Identifiable, Hashable {
    var id: String { "\(networkId)-\(lineId)" }
    let networkId: String
    let lineId: String
    let lineName: String
    let lineColor: String?
    let routeLongName: String?
    let routeShortName: String?
    let routeColor: String?
    /// Métadonnée d'affichage issue du catalogue IDFM, jamais enregistrée en BDD.
    var idfmBadgeMode: String? = nil

    /// Même logique que `BusRoute.displayName` (accueil).
    var badgeLabel: String {
        if let short = routeShortName, !short.isEmpty { return short }
        if let long = routeLongName, !long.isEmpty { return long }
        return lineName
    }

    var badgeMode: String? {
        IDFMTransportSource.matches(networkId) ? idfmBadgeMode : nil
    }

    var displayTitle: String {
        if let routeLongName, !routeLongName.isEmpty { return routeLongName }
        return lineName
    }

    private var effectiveColorHex: String? {
        if let routeColor, !routeColor.isEmpty { return routeColor }
        return lineColor
    }

    var color: Color {
        guard let hex = effectiveColorHex, !hex.isEmpty else { return .blue }
        return Color(hex: hex) ?? .blue
    }

    var badgeColor: Color {
        color.darken(by: 0.16)
    }

    var badgeTextColor: Color {
        badgeColor.readableTextColor
    }
}

/// Calendrier et alertes propres à un trajet. Les autorisations système et les
/// préférences globales restent prioritaires côté serveur.
struct FavoriteTripAlertPreferences: Codable, Hashable {
    /// Numérotation ISO : lundi = 1, dimanche = 7. Une liste vide suspend le trajet.
    var weekdays: [Int]
    var approaching: Bool
    var liveStarted: Bool
    var delay: Bool
    var cancellation: Bool
    var leadMinutes: Int
    var stopsBefore: Int

    static let legacyDefaults = FavoriteTripAlertPreferences(liveStarted: false)
    static let leadMinuteOptions = [2, 5, 10, 15]

    init(
        weekdays: [Int] = Array(1...7),
        approaching: Bool = true,
        liveStarted: Bool = true,
        delay: Bool = true,
        cancellation: Bool = true,
        leadMinutes: Int = 5,
        stopsBefore: Int = 3
    ) {
        self.weekdays = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        self.approaching = approaching
        self.liveStarted = liveStarted
        self.delay = delay
        self.cancellation = cancellation
        self.leadMinutes = min(30, max(1, leadMinutes))
        self.stopsBefore = min(5, max(1, stopsBefore))
    }

    var hasEnabledAlerts: Bool {
        approaching || liveStarted || delay || cancellation
    }

    /// Projection pour l'édition et l'enregistrement, sans modifier un favori
    /// existant lors de sa simple consultation.
    func availableAlerts(hasConnectPlus: Bool) -> Self {
        guard !hasConnectPlus else { return self }
        var available = self
        available.approaching = false
        available.liveStarted = false
        return available
    }

    func runsOnSelectedWeekday(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let isoWeekday = (calendar.component(.weekday, from: date) + 5) % 7 + 1
        return weekdays.contains(isoWeekday)
    }

    private enum CodingKeys: String, CodingKey {
        case weekdays, approaching, delay, cancellation
        case liveStarted, leadMinutes, stopsBefore
        case liveStartedSnake = "live_started"
        case leadMinutesSnake = "lead_minutes"
        case stopsBeforeSnake = "stops_before"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Les favoris passent par convertFromSnakeCase ; le décodage JSON direct
        // reste compatible pour les caches et tests.
        self.init(
            weekdays: try values.decodeIfPresent([Int].self, forKey: .weekdays) ?? Array(1...7),
            approaching: try values.decodeIfPresent(Bool.self, forKey: .approaching) ?? true,
            liveStarted: try values.decodeIfPresent(Bool.self, forKey: .liveStarted)
                ?? values.decodeIfPresent(Bool.self, forKey: .liveStartedSnake) ?? false,
            delay: try values.decodeIfPresent(Bool.self, forKey: .delay) ?? true,
            cancellation: try values.decodeIfPresent(Bool.self, forKey: .cancellation) ?? true,
            leadMinutes: try values.decodeIfPresent(Int.self, forKey: .leadMinutes)
                ?? values.decodeIfPresent(Int.self, forKey: .leadMinutesSnake) ?? 5,
            stopsBefore: try values.decodeIfPresent(Int.self, forKey: .stopsBefore)
                ?? values.decodeIfPresent(Int.self, forKey: .stopsBeforeSnake) ?? 3
        )
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Array(Set(weekdays.filter { (1...7).contains($0) })).sorted(), forKey: .weekdays)
        try values.encode(approaching, forKey: .approaching)
        try values.encode(liveStarted, forKey: .liveStartedSnake)
        try values.encode(delay, forKey: .delay)
        try values.encode(cancellation, forKey: .cancellation)
        try values.encode(min(30, max(1, leadMinutes)), forKey: .leadMinutesSnake)
        try values.encode(min(5, max(1, stopsBefore)), forKey: .stopsBeforeSnake)
    }
}

struct FavoriteTrip: Identifiable, Decodable, Hashable {
    var id: String { "\(networkId)-\(tripId)-\(departureStopId)-\(arrivalStopId)" }
    let networkId: String
    let tripId: String
    let routeId: String?
    let routeShortName: String?
    let routeColor: String?
    let routeTextColor: String?
    let tripHeadsign: String?
    let departureStopId: String
    let departureStopName: String
    let arrivalStopId: String
    let arrivalStopName: String
    let directionId: Int?
    let citywayVjourneyId: Int?
    let scheduledDepartureTime: String?
    let scheduledArrivalTime: String?
    let createdAt: Date?
    var alertPreferences: FavoriteTripAlertPreferences? = nil

    /// NULL conserve les anciens favoris et leur calendrier quotidien, sans
    /// activer automatiquement la nouvelle alerte de démarrage GPS.
    var effectiveAlertPreferences: FavoriteTripAlertPreferences {
        alertPreferences ?? .legacyDefaults
    }

    var lineColor: Color {
        guard let routeColor, !routeColor.isEmpty else { return .blue }
        return Color(hex: routeColor) ?? .blue
    }

    var textColor: Color {
        guard let routeTextColor, !routeTextColor.isEmpty else { return .white }
        return Color(hex: routeTextColor) ?? .white
    }

    var badgeColor: Color {
        lineColor.darken(by: 0.16)
    }

    var badgeTextColor: Color {
        badgeColor.readableTextColor
    }

    var lineDisplayName: String {
        if let routeShortName, !routeShortName.isEmpty { return routeShortName }
        return routeId ?? "?"
    }
}

// MARK: - Available trip (de get_available_trips)

struct AvailableTrip: Decodable {
    let tripId: String
    let networkId: String?
    let routeId: String?
    let directionId: Int?
    var firstDepartureTime: String?
    var lastArrivalTime: String?
    let tripHeadsign: String?
    /// The source headsign remains available for identity and legacy integrations.
    var tripDisplayHeadsign: String? = nil
    var displayHeadsign: String? { tripDisplayHeadsign ?? tripHeadsign }
    /// Rempli après fetch du 1er stop réel — exclu du décodage JSON
    var realFirstMinutes: Int = Int.max
    /// Published schedules keep the operating day separate from the civil day
    /// shown by the date picker. Raw GTFS clocks remain unchanged (e.g. 25:37).
    var gtfsServiceDate: Date? = nil
    var gtfsCivilDayOffset: Int = 0

    var scheduleIdentity: String {
        guard let date = gtfsServiceDate else { return tripId }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return day + "|" + tripId
    }

    var civilDepartureMinutes: Int {
        let minutes = departureMinutes
        return minutes == Int.max ? minutes : minutes + gtfsCivilDayOffset * 1440
    }

    enum CodingKeys: String, CodingKey {
        case tripId, networkId, routeId, directionId
        case firstDepartureTime, lastArrivalTime, tripHeadsign, tripDisplayHeadsign
        // realFirstMinutes intentionnellement absent → pas décodé
    }

    /// Minutes depuis minuit (préserve heures > 24 pour services nocturnes).
    /// Retourne Int.max si non disponible → trié à la fin.
    var sortMinutes: Int {
        guard let t = firstDepartureTime ?? lastArrivalTime, !t.isEmpty else { return Int.max }
        // Supporte "HH:MM", "HH:MM:SS", "H:MM:SS"
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return Int.max }
        return parts[0] * 60 + parts[1]
    }

    var departureMinutes: Int { realFirstMinutes != Int.max ? realFirstMinutes : sortMinutes }

    var formattedDeparture: String {
        guard let t = firstDepartureTime else { return "--:--" }
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return t }
        return String(format: "%02d:%02d", parts[0] % 24, parts[1])
    }

    func formattedDepartureWithDelay(_ delay: Int) -> String {
        guard let t = firstDepartureTime else { return "--:--" }
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return t }
        let total = parts[0] * 60 + parts[1] + delay
        return String(format: "%02d:%02d", (total / 60) % 24, total % 60)
    }
}

// MARK: - Stop time with embedded stop info

struct StopTimeEntry: Identifiable, Decodable {
    var id: String { "\(stopId ?? "?")-\(stopSequence ?? 0)" }
    let stopId: String?
    let arrivalTime: String?
    let departureTime: String?
    let stopSequence: Int?
    let stops: StopInfo?

    var displayName: String { stops?.stopName ?? stopId ?? "?" }
    var displayTime: String {
        let t = departureTime ?? arrivalTime ?? ""
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return t.isEmpty ? "--:--" : t }
        return String(format: "%02d:%02d", parts[0] % 24, parts[1])
    }
    var departureDate: Date? {
        let t = departureTime ?? arrivalTime ?? ""
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.hour = parts[0] % 24; c.minute = parts[1]; c.second = parts.count > 2 ? parts[2] : 0
        return Calendar.current.date(from: c)
    }
    var isPassed: Bool {
        guard let d = departureDate else { return true }
        return d.timeIntervalSinceNow < -30
    }

    func departureDate(referenceDate: Date) -> Date? {
        let t = departureTime ?? arrivalTime ?? ""
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let rawHour = parts[0]
        let minute = parts[1]
        let second = parts.count > 2 ? parts[2] : 0
        let dayOffset = rawHour / 24
        let hour = rawHour % 24

        var comps = Calendar.current.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let base = Calendar.current.date(from: comps) else { return nil }
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: base)
    }
}

struct StopInfo: Decodable {
    let stopId: String?
    let stopName: String?
    let city: String?
    let stopDesc: String?
    let stopLat: Double?
    let stopLon: Double?
    /// nil preserves legacy inference. Published feeds set false and supply city
    /// explicitly, including STAR's documented stop_desc fallback in the adapter.
    var stopDescIsCity: Bool? = nil
}

/// Résolution des libellés de ville pour la timeline horaires (comme bus-connect + propagation).
enum TimetableStopCity {
    static func folded(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// « PONT-SAINTE-MAXENCE - Mairie » + city Pont-Sainte-Maxence → « Mairie ».
    static func displayStopName(_ stopName: String, city: String?) -> String {
        let name = stopName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let city, !city.isEmpty else { return name }
        let separators = [" - ", " – ", " — ", ": "]
        for sep in separators {
            guard let range = name.range(of: sep) else { continue }
            let prefix = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(name[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty, !rest.isEmpty else { continue }
            if folded(prefix) == folded(city) {
                return rest
            }
        }
        return name
    }

    static func directCity(for stop: StopTimeEntry) -> String? {
        let name = stop.displayName
        if stop.stops?.stopDescIsCity == false {
            let city = stop.stops?.city?.trimmingCharacters(in: .whitespacesAndNewlines)
            return city.flatMap { $0.isEmpty ? nil : $0 }
        }
        if let city = stop.stops?.city, !city.isEmpty, city.lowercased() != name.lowercased() {
            return city
        }
        if stop.stops?.stopDescIsCity != false, let desc = stop.stops?.stopDesc, !desc.isEmpty, desc != name {
            return desc
        }
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2 {
            let city = parts[0].trimmingCharacters(in: .whitespaces)
            if city.count > 1 { return city }
        }
        return nil
    }

    /// Propage la dernière ville connue vers les arrêts intermédiaires sans ville explicite.
    static func propagated(for stops: [StopTimeEntry]) -> [Int: String] {
        var direct: [Int: String] = [:]
        for (i, stop) in stops.enumerated() {
            if let c = directCity(for: stop) { direct[i] = c }
        }
        var result: [Int: String] = [:]
        var lastCity: String? = nil
        for i in stops.indices {
            if stops[i].stops?.stopDescIsCity == false {
                result[i] = direct[i]
                lastCity = nil
                continue
            }
            if let c = direct[i] { lastCity = c }
            if let c = lastCity { result[i] = c }
        }
        return result
    }

    static func label(for stop: StopTimeEntry, at index: Int, in stops: [StopTimeEntry]) -> String? {
        propagated(for: stops)[index]
    }

    static func directCity(for stop: MapStopItem) -> String? {
        let name = stop.stopName
        if stop.cityIsExplicit == true {
            let city = stop.city?.trimmingCharacters(in: .whitespacesAndNewlines)
            return city.flatMap { $0.isEmpty ? nil : $0 }
        }
        if let city = stop.city, !city.isEmpty, city.lowercased() != name.lowercased() {
            return city
        }
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2 {
            let city = parts[0].trimmingCharacters(in: .whitespaces)
            if city.count > 1 { return city }
        }
        return nil
    }

    /// Propage les villes sur une séquence d’arrêts carte (même logique que la timeline).
    static func propagated(for stops: [MapStopItem]) -> [Int: String] {
        var direct: [Int: String] = [:]
        for (i, stop) in stops.enumerated() {
            if let c = directCity(for: stop) { direct[i] = c }
        }
        var result: [Int: String] = [:]
        var lastCity: String? = nil
        for i in stops.indices {
            if stops[i].cityIsExplicit == true {
                result[i] = direct[i]
                lastCity = nil
                continue
            }
            if let c = direct[i] { lastCity = c }
            if let c = lastCity { result[i] = c }
        }
        return result
    }

    static func label(for stop: MapStopItem, in stops: [MapStopItem]) -> String? {
        if let index = stops.firstIndex(where: { $0.id == stop.id })
            ?? stops.firstIndex(where: { $0.stopId == stop.stopId }) {
            return propagated(for: stops)[index]
        }
        return directCity(for: stop)
    }

    /// Même logique que `TimetableViewModel.cityLabel(for:)` pour un arrêt carte.
    static func label(
        for mapStop: MapStopItem,
        stopTimes: [StopTimeEntry],
        tripStops: [MapStopItem]
    ) -> String? {
        if let entry = stopTimes.first(where: { ($0.stopId ?? "") == mapStop.stopId }),
           let index = stopTimes.firstIndex(where: { $0.id == entry.id }) {
            return propagated(for: stopTimes)[index] ?? directCity(for: entry)
        }
        if let index = tripStops.firstIndex(where: { $0.stopId == mapStop.stopId }) {
            return propagated(for: tripStops)[index]
        }
        return directCity(for: mapStop)
    }
}

// MARK: - Annulations / Retards manuels

struct CancelledTrip: Decodable {
    let tripId: String
    let reason: String?
}

struct DelayedTrip: Decodable {
    let tripId: String
    let delayMinutes: Int
    let reason: String?
}

extension Array where Element == CancelledTrip {
    /// Index par `trip_id` — tolère les doublons (import admin / re-saisie).
    func dictionaryByTripId() -> [String: String] {
        var result: [String: String] = [:]
        for row in self {
            result[row.tripId] = row.reason ?? ""
        }
        return result
    }
}

extension Array where Element == DelayedTrip {
    /// Index par `trip_id` — en cas de doublons, conserve le retard le plus élevé.
    func dictionaryByTripId() -> [String: DelayedTrip] {
        var result: [String: DelayedTrip] = [:]
        for row in self {
            if let existing = result[row.tripId], existing.delayMinutes >= row.delayMinutes {
                continue
            }
            result[row.tripId] = row
        }
        return result
    }
}

// MARK: - Direction (terminus d'une ligne)

struct RouteDirection: Identifiable, Decodable {
    var id: Int { directionId }
    let directionId: Int
    let terminusNames: [String]

    var displayName: String {
        terminusNames.joined(separator: " / ")
    }
}

// MARK: - Active vehicle position (realtime)

struct ActiveVehiclePosition: Decodable, Identifiable {
    let vehicleId: String?
    let vehicleLabel: String?
    let networkId: String?
    let routeId: String?
    let tripId: String?
    let directionId: Int?
    let stopId: String?
    let stopSequence: Int?
    let currentStatus: String?
    let latitude: Double?
    let longitude: Double?
    let lat: Double?
    let lon: Double?
    let bearing: Double?
    let speed: Double?
    let timestamp: String?
    /// `true` quand la position n'est pas issue d'une API véhicule (GPS) mais
    /// calculée de façon approximative à partir des horaires temps réel
    /// (GTFS-RT trip updates / SIRI) — utilisé pour les réseaux sans API véhicule.
    var isApproximate: Bool = false
    /// Verified operating day for an IDFM forecast-backed position. It is not
    /// inferred from a reused trip ID or the clock displayed on the screen.
    var gtfsServiceDay: String? = nil

    /// Position interpolée (`approx_…`), même si `isApproximate` a été perdu au décodage JSON.
    var isApproximatePosition: Bool {
        if isApproximate { return true }
        if vehicleId?.hasPrefix("approx_") == true { return true }
        return id.hasPrefix("approx_")
    }

    /// `isApproximate` n'est pas décodé depuis le JSON Supabase/GTFS : il est
    /// positionné côté client. On l'exclut donc des clés de décodage.
    private enum CodingKeys: String, CodingKey {
        case vehicleId, vehicleLabel, networkId, routeId, tripId, directionId
        case stopId, stopSequence, currentStatus, latitude, longitude, lat, lon
        case bearing, speed, timestamp
    }

    var id: String {
        if let vehicleId, !vehicleId.isEmpty { return vehicleId }
        if let tripId, !tripId.isEmpty { return "trip-\(tripId)" }
        let la = coordinate?.latitude ?? 0
        let lo = coordinate?.longitude ?? 0
        return "coord-\(la)-\(lo)"
    }

    var coordinate: CLLocationCoordinate2D? {
        let resolvedLat = latitude ?? lat
        let resolvedLon = longitude ?? lon
        guard let resolvedLat, let resolvedLon else { return nil }
        guard (-90.0...90.0).contains(resolvedLat), (-180.0...180.0).contains(resolvedLon) else { return nil }
        return CLLocationCoordinate2D(latitude: resolvedLat, longitude: resolvedLon)
    }

    /// Unix time d’un `timestamp` GTFS-RT. Ignore `0` / enums 0–2 (Bibus n’envoie pas d’heure).
    static func dateFromRealtimeTimestamp(_ raw: String?) -> Date? {
        guard let ts = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !ts.isEmpty,
              let secs = Double(ts) else { return nil }
        var seconds = secs
        if seconds >= 1_000_000_000_000 { seconds /= 1000 }
        guard seconds >= 1_000_000_000 else { return nil }
        let date = Date(timeIntervalSince1970: seconds)
        guard Date().timeIntervalSince(date) >= -120 else { return nil }
        return date
    }

    /// Secondes écoulées depuis la dernière mise à jour RT. `nil` si pas de timestamp.
    var elapsedSeconds: Int? {
        guard let date = Self.dateFromRealtimeTimestamp(timestamp) else { return nil }
        return max(0, Int(-date.timeIntervalSinceNow))
    }

    /// Signal dégradé : données RT vieilles de 30 s à 2 min.
    var isStale: Bool { (elapsedSeconds ?? 0) >= 30 }

    /// Déconnecté : données RT vieilles de 2 min ou plus → position non fiable.
    var isVeryStale: Bool { (elapsedSeconds ?? 0) >= 120 }

    /// Clé unique inter-réseaux (vehicleId, tripId, etc. peuvent se recouper).
    var globalMapKey: String {
        let network = SupabaseService.normalizedNetworkId(networkId ?? "unknown")
        if let vehicleId, !vehicleId.isEmpty {
            return "\(network)|v:\(vehicleId)"
        }
        if let tripId, !tripId.isEmpty {
            return "\(network)|t:\(tripId)"
        }
        if let coordinate {
            let lat = (coordinate.latitude * 10_000).rounded() / 10_000
            let lon = (coordinate.longitude * 10_000).rounded() / 10_000
            return "\(network)|c:\(lat),\(lon)"
        }
        return "\(network)|fallback:\(id)"
    }

    var routeCacheKey: String? {
        guard let routeId, !routeId.isEmpty else { return nil }
        return "\(SupabaseService.normalizedNetworkId(networkId ?? ""))|\(routeId)"
    }

    var vehicleTypeCacheKey: String? {
        guard let vehicleId, !vehicleId.isEmpty else { return nil }
        return "\(SupabaseService.normalizedNetworkId(networkId ?? ""))|\(vehicleId)"
    }
}

// MARK: - Vehicle details (brand / model, fleet metadata)

/// Détails statiques d'un véhicule (modèle et marque). Stocké côté Supabase
/// dans la table `vehicle_details`, indexé par `(network_id, vehicle_id)`.
/// Le format suit l'implémentation existante de bus-connect.
struct VehicleDetails: Decodable, Identifiable {
    let vehicleId: String
    let brand: String?
    let model: String?
    let vehicleType: String?

    var id: String { vehicleId }

    /// Concatène marque + modèle façon "Mercedes - Citaro".
    /// Renvoie `nil` si aucune donnée exploitable n'est disponible.
    var brandModelLabel: String? {
        let b = brand?.trimmingCharacters(in: .whitespacesAndNewlines)
        let m = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (b?.isEmpty == false ? b : nil, m?.isEmpty == false ? m : nil) {
        case let (b?, m?): return "\(b) - \(m)"
        case let (b?, nil): return b
        case let (nil, m?): return m
        default: return nil
        }
    }
}

// MARK: - Vehicle stop row (for tap popup)

struct VehicleStopRow: Identifiable {
    var id: Int { sequence }
    let sequence: Int
    /// GTFS `stop_id` — permet d’ancrer le véhicule quand `stop_sequence` manque dans le flux RT.
    let stopId: String?
    let stopName: String
    let stopDesc: String?
    let city: String?
    let lat: Double?
    let lon: Double?
    let scheduledTime: String

    init(
        sequence: Int,
        stopId: String?,
        stopName: String,
        stopDesc: String?,
        city: String?,
        lat: Double?,
        lon: Double?,
        scheduledTime: String
    ) {
        self.sequence = sequence
        self.stopId = stopId
        self.stopName = stopName
        self.stopDesc = stopDesc
        self.city = city
        self.lat = lat
        self.lon = lon
        self.scheduledTime = scheduledTime
    }

    /// Formats HH:MM from "HH:MM:SS" (supports hours > 24)
    var displayTime: String {
        let parts = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return scheduledTime.isEmpty ? "" : scheduledTime }
        return String(format: "%02d:%02d", parts[0] % 24, parts[1])
    }

    /// Returns the realtime time string given a delay in minutes.
    func displayTimeWithDelay(_ delay: Int) -> String {
        let parts = scheduledTime.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return displayTime }
        let totalMins = parts[0] * 60 + parts[1] + delay
        let h = (totalMins / 60) % 24
        let m = totalMins % 60
        return String(format: "%02d:%02d", h < 0 ? h + 24 : h, abs(m))
    }

    /// Même logique que `StopTimeEntry.departureDate` (heures > 24, jour suivant).
    func scheduledDepartureDate(referenceDate: Date = Date()) -> Date? {
        let t = scheduledTime.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = t.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let rawHour = parts[0]
        let minute = parts[1]
        let second = parts.count > 2 ? parts[2] : 0
        let dayOffset = rawHour / 24
        let hour = rawHour % 24
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let base = Calendar.current.date(from: comps) else { return nil }
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: base)
    }

    init(stopTime: StopTimeEntry) {
        sequence = stopTime.stopSequence ?? 0
        stopId = stopTime.stopId
        stopName = stopTime.displayName
        stopDesc = stopTime.stops?.stopDesc
        city = stopTime.stops?.city
        lat = stopTime.stops?.stopLat
        lon = stopTime.stops?.stopLon
        scheduledTime = stopTime.departureTime ?? stopTime.arrivalTime ?? ""
    }
}

// MARK: - Support Tickets

struct SupportTicket: Identifiable, Decodable {
    let id: Int
    let ticketNumber: String
    let subject: String
    let category: String
    let priority: String
    let status: String
    let initialMessage: String?
    let createdAt: Date?
    let updatedAt: Date?
    let messageCount: Int?
    let lastMessageAt: Date?
    let networkId: String?
    let routeId: String?

    var statusDisplay: String {
        switch status {
        case "open": return "Ouvert"
        case "in_progress": return "En cours"
        case "waiting_user": return "En attente"
        case "resolved": return "Résolu"
        case "closed": return "Fermé"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "open": return .blue
        case "in_progress": return .orange
        case "waiting_user": return .purple
        case "resolved": return .green
        case "closed": return Color(.systemGray)
        default: return .secondary
        }
    }

    var categoryDisplay: String {
        switch category {
        case "retard_avance": return "Retard / Avance"
        case "information": return "Information"
        case "partenariat": return "Partenariat"
        case "technique": return "Technique"
        default: return category
        }
    }

    var categoryIcon: String {
        switch category {
        case "retard_avance": return "clock.badge.exclamationmark"
        case "information": return "info.circle"
        case "partenariat": return "briefcase"
        case "technique": return "wrench.and.screwdriver"
        default: return "questionmark.circle"
        }
    }

    var priorityDisplay: String {
        switch priority {
        case "low": return "Basse"
        case "medium": return "Moyenne"
        case "high": return "Haute"
        case "urgent": return "Urgente"
        default: return priority
        }
    }

    var priorityColor: Color {
        switch priority {
        case "low": return Color(.systemGray)
        case "medium": return .blue
        case "high": return .orange
        case "urgent": return .red
        default: return .secondary
        }
    }

    var hasUnreadReply: Bool { status == "waiting_user" }
}

struct AdminTicketStats: Decodable {
    let total: Int?
    let open: Int?
    let inProgress: Int?
    let waitingUser: Int?
    let resolved: Int?
    let closed: Int?
    let highPriority: Int?
}

struct AdminTicketsListResponse: Decodable {
    let tickets: [AdminSupportTicket]
    let total: Int?
}

struct AdminSupportTicket: Identifiable, Decodable {
    let id: Int
    let ticketNumber: String
    let subject: String
    let category: String
    let priority: String
    let status: String
    let initialMessage: String?
    let createdAt: Date?
    let updatedAt: Date?
    let messageCount: Int?
    let lastMessageAt: Date?
    let networkId: String?
    let routeId: String?
    let userUsername: String?
    let userEmail: String?
    let userAvatarUrl: String?

    var statusDisplay: String {
        switch status {
        case "open": return "Ouvert"
        case "in_progress": return "En cours"
        case "waiting_user": return "En attente"
        case "resolved": return "Résolu"
        case "closed": return "Fermé"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "open": return .blue
        case "in_progress": return .orange
        case "waiting_user": return .purple
        case "resolved": return .green
        case "closed": return Color(.systemGray)
        default: return .secondary
        }
    }

    var categoryDisplay: String {
        switch category {
        case "retard_avance": return "Retard / Avance"
        case "information": return "Information"
        case "partenariat": return "Partenariat"
        case "technique": return "Technique"
        default: return category
        }
    }

    var priorityDisplay: String {
        switch priority {
        case "low": return "Basse"
        case "medium": return "Moyenne"
        case "high": return "Haute"
        case "urgent": return "Urgente"
        default: return priority
        }
    }

    var priorityColor: Color {
        switch priority {
        case "low": return Color(.systemGray)
        case "medium": return .blue
        case "high": return .orange
        case "urgent": return .red
        default: return .secondary
        }
    }

    var resolvedAvatarURL: String? {
        AdminSupportTicketHelpers.resolveAvatarURL(userAvatarUrl)
    }
}

struct AdminSupportTicketDetail: Decodable {
    let id: Int
    let ticketNumber: String
    let userId: String?
    let subject: String
    let category: String
    let priority: String
    let status: String
    let initialMessage: String
    let createdAt: Date?
    let updatedAt: Date?
    let closedAt: Date?
    let networkId: String?
    let routeId: String?
    let userUsername: String?
    let userEmail: String?
    let userAvatarUrl: String?

    var statusDisplay: String {
        switch status {
        case "open": return "Ouvert"
        case "in_progress": return "En cours"
        case "waiting_user": return "En attente"
        case "resolved": return "Résolu"
        case "closed": return "Fermé"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "open": return .blue
        case "in_progress": return .orange
        case "waiting_user": return .purple
        case "resolved": return .green
        case "closed": return Color(.systemGray)
        default: return .secondary
        }
    }

    var categoryDisplay: String {
        switch category {
        case "retard_avance": return "Retard / Avance"
        case "information": return "Information"
        case "partenariat": return "Partenariat"
        case "technique": return "Technique"
        default: return category
        }
    }

    var priorityDisplay: String {
        switch priority {
        case "low": return "Basse"
        case "medium": return "Moyenne"
        case "high": return "Haute"
        case "urgent": return "Urgente"
        default: return priority
        }
    }

    var priorityColor: Color {
        switch priority {
        case "low": return Color(.systemGray)
        case "medium": return .blue
        case "high": return .orange
        case "urgent": return .red
        default: return .secondary
        }
    }

    var resolvedAvatarURL: String? {
        AdminSupportTicketHelpers.resolveAvatarURL(userAvatarUrl)
    }
}

struct AdminTicketDetailsResponse: Decodable {
    let ticket: AdminSupportTicketDetail
    let messages: [TicketMessage]
}

enum AdminSupportTicketHelpers {
    static func resolveAvatarURL(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        return Config.supabaseURL + "/storage/v1/object/public/user-avatars/\(path)"
    }

    static func resolveMessageAvatarURL(_ path: String?) -> String? {
        resolveAvatarURL(path)
    }
}

struct TicketAttachment: Decodable {
    let url: String
    let name: String?
    let size: Int?
    let type: String?

    // Gère les deux formats : string brute ou objet {url, name, ...}
    init(from decoder: Decoder) throws {
        if let str = try? decoder.singleValueContainer().decode(String.self) {
            url = str; name = nil; size = nil; type = nil
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url  = try c.decode(String.self, forKey: .url)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            size = try c.decodeIfPresent(Int.self,    forKey: .size)
            type = try c.decodeIfPresent(String.self, forKey: .type)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case url, name, size, type
    }
}

struct TicketMessage: Identifiable, Decodable {
    let id: Int
    let ticketId: Int?
    let userId: String?
    let message: String
    let isAdmin: Bool
    let isInternalNote: Bool
    let createdAt: Date?
    let username: String?
    let avatarUrl: String?
    let attachments: [TicketAttachment]?
}

struct TicketDetailsResponse: Decodable {
    let ticket: SupportTicketDetail
    let messages: [TicketMessage]
}

struct SupportTicketDetail: Decodable {
    let id: Int
    let ticketNumber: String
    let userId: String?
    let subject: String
    let category: String
    let priority: String
    let status: String
    let initialMessage: String
    let createdAt: Date?
    let updatedAt: Date?
    let closedAt: Date?
    let networkId: String?
    let routeId: String?

    var statusDisplay: String {
        switch status {
        case "open": return "Ouvert"
        case "in_progress": return "En cours"
        case "waiting_user": return "En attente"
        case "resolved": return "Résolu"
        case "closed": return "Fermé"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "open": return .blue
        case "in_progress": return .orange
        case "waiting_user": return .purple
        case "resolved": return .green
        case "closed": return Color(.systemGray)
        default: return .secondary
        }
    }

    var categoryDisplay: String {
        switch category {
        case "retard_avance": return "Retard / Avance"
        case "information": return "Information"
        case "partenariat": return "Partenariat"
        case "technique": return "Technique"
        default: return category
        }
    }

    var priorityDisplay: String {
        switch priority {
        case "low": return "Basse"
        case "medium": return "Moyenne"
        case "high": return "Haute"
        case "urgent": return "Urgente"
        default: return priority
        }
    }

    var priorityColor: Color {
        switch priority {
        case "low": return Color(.systemGray)
        case "medium": return .blue
        case "high": return .orange
        case "urgent": return .red
        default: return .secondary
        }
    }
}

// MARK: - Color hex helper

extension Color {
    init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&int) else { return nil }
        let r, g, b: UInt64
        switch hex.count {
        case 6:
            (r, g, b) = (int >> 16, int >> 8 & 0xFF, int & 0xFF)
        default:
            return nil
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255
        )
    }

    private var rgbComponents: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        let uiColor = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return (r, g, b, a)
    }

    var isDarkForContrast: Bool {
        guard let c = rgbComponents else { return false }
        let luminance = (0.299 * c.r + 0.587 * c.g + 0.114 * c.b)
        return luminance < 0.53
    }

    var readableTextColor: Color {
        isDarkForContrast ? .white : .black
    }

    /// `#RRGGBB` pour ColorPicker / export SVG.
    var hexRGBString: String? {
        guard let c = rgbComponents else { return nil }
        let r = Int(round(c.r * 255))
        let g = Int(round(c.g * 255))
        let b = Int(round(c.b * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    func darken(by amount: CGFloat) -> Color {
        guard let c = rgbComponents else { return self }
        let clamped = max(0, min(1, amount))
        return Color(
            .sRGB,
            red: max(0, c.r * (1 - clamped)),
            green: max(0, c.g * (1 - clamped)),
            blue: max(0, c.b * (1 - clamped)),
            opacity: c.a
        )
    }

    /// Éclaircit vers le blanc (mix RGB). `amount` 0…1.
    func lighten(by amount: CGFloat) -> Color {
        guard let c = rgbComponents else { return self }
        let clamped = max(0, min(1, amount))
        return Color(
            .sRGB,
            red: min(1, c.r + (1 - c.r) * clamped),
            green: min(1, c.g + (1 - c.g) * clamped),
            blue: min(1, c.b + (1 - c.b) * clamped),
            opacity: c.a
        )
    }
}

// MARK: - Collocated stops index

/// Snapshot calculé hors MainActor pour `CollocatedStopsIndex.ensureLoaded()`.
private struct CollocatedStopsIndexSnapshot: Sendable {
    let stops: [BusStop]
    let stopsByLocationKey: [String: [BusStop]]
    let collocatedGroupByStopId: [String: [BusStop]]
}

/// Index global des arrêts au même emplacement (multi-réseaux / même nom proche).
@MainActor
final class CollocatedStopsIndex {
    static let shared = CollocatedStopsIndex()

    nonisolated private static let stopLocationScale = 10_000.0
    /// Même rayon que les cards lignes / hub horaires (multi-réseaux à ~200 m).
    nonisolated private static let collocatedMaxDistanceMeters = 200.0

    private var stops: [BusStop] = []
    private var stopsByLocationKey: [String: [BusStop]] = [:]
    private var collocatedGroupByStopId: [String: [BusStop]] = [:]
    private var isLoaded = false
    private var loadTask: Task<Void, Never>?

    private init() {}

    func ensureLoaded() async {
        if isLoaded { return }
        if let loadTask {
            await loadTask.value
            return
        }
        // Fetch + calcul hors MainActor, puis install rapide sur le main.
        let task = Task.detached(priority: .utility) {
            do {
                let fetched = try await SupabaseService.shared.fetchAllBusStops()
                let snapshot = CollocatedStopsIndex.makeSnapshot(from: fetched)
                await CollocatedStopsIndex.shared.install(snapshot)
            } catch {
                print("CollocatedStopsIndex: chargement impossible — \(error.localizedDescription)")
            }
        }
        loadTask = task
        await task.value
    }

    private func install(_ snapshot: CollocatedStopsIndexSnapshot) {
        stops = snapshot.stops
        stopsByLocationKey = snapshot.stopsByLocationKey
        collocatedGroupByStopId = snapshot.collocatedGroupByStopId
        isLoaded = !snapshot.stops.isEmpty
    }

    /// Calcul lourd (tous les arrêts France) — safe hors MainActor.
    nonisolated private static func makeSnapshot(from allStops: [BusStop]) -> CollocatedStopsIndexSnapshot {
        var locationGroups: [String: [BusStop]] = [:]
        locationGroups.reserveCapacity(allStops.count / 3)
        for stop in allStops {
            let key = locationKey(lat: stop.stopLat, lon: stop.stopLon)
            locationGroups[key, default: []].append(stop)
        }
        let lookup = buildCollocatedLookup(stops: allStops, stopsByLocationKey: locationGroups)
        return CollocatedStopsIndexSnapshot(
            stops: allStops,
            stopsByLocationKey: locationGroups,
            collocatedGroupByStopId: lookup
        )
    }

    func mergeStops(_ newStops: [BusStop], rebuild: Bool = true) {
        guard !newStops.isEmpty else { return }
        // Évite `Set(stops.map(\.id))` (O(n) + alloc) à chaque merge — freeze UI
        // quand l’index France est déjà chargé.
        var seen = Set(collocatedGroupByStopId.keys)
        if seen.count < stops.count {
            seen.formUnion(stops.map(\.id))
        }
        var didAdd = false
        for stop in newStops where seen.insert(stop.id).inserted {
            stops.append(stop)
            let key = Self.locationKey(lat: stop.stopLat, lon: stop.stopLon)
            stopsByLocationKey[key, default: []].append(stop)
            didAdd = true
        }
        guard didAdd else { return }
        // Ne pas poser isLoaded : un merge partiel (ex. un réseau) ne doit pas
        // empêcher ensureLoaded() de charger le catalogue France en fond.
        // Rebuild hors MainActor — `buildCollocatedLookup` sur toute la France fige sinon l’UI.
        if rebuild {
            scheduleCollocatedRebuild()
        }
    }

    func rebuild(with allStops: [BusStop]) {
        install(Self.makeSnapshot(from: allStops))
    }

    func collocatedStops(for stop: BusStop) -> [BusStop] {
        collocatedGroupByStopId[stop.id] ?? [stop]
    }

    /// Hub explicite (établissement, gare…) : tous ces arrêts partagent le même groupe affiché.
    func pinHubGroup(_ hubStops: [BusStop]) {
        guard !hubStops.isEmpty else { return }
        // Pas de rebuild async : il écraserait l’épingle (noms d’établissements ≠ grouping auto).
        mergeStops(hubStops, rebuild: false)
        var seen = Set<String>()
        let sorted = hubStops
            .filter { seen.insert($0.id).inserted }
            .sorted { networkSortKey($0.networkId) < networkSortKey($1.networkId) }
        for stop in sorted {
            collocatedGroupByStopId[stop.id] = sorted
        }
    }

    /// « Collège Aubrac » ↔ « Collège Lucie et Raymond Aubrac » (tokens significatifs communs).
    static func establishmentNameMatches(_ establishmentTitle: String, stopName: String) -> Bool {
        let title = normalizedStopNameForGrouping(establishmentTitle)
        let stop = normalizedStopNameForGrouping(stopName)
        guard !title.isEmpty, !stop.isEmpty else { return false }
        if title == stop || title.contains(stop) || stop.contains(title) { return true }
        let titleTokens = Set(
            title.split(separator: " ").map(String.init).filter { $0.count >= 4 }
        )
        let stopTokens = Set(
            stop.split(separator: " ").map(String.init).filter { $0.count >= 4 }
        )
        let anchors = titleTokens.intersection(stopTokens)
        guard !anchors.isEmpty else { return false }
        if anchors.contains(where: { $0.count >= 5 }) { return true }
        return anchors.count >= 2
    }

    func collocatedStopsForSchedule(for stop: BusStop) -> [BusStop]? {
        let group = collocatedStops(for: stop)
        if group.count > 1 || Set(group.map(\.networkId)).count > 1 {
            return group
        }
        return nil
    }

    /// Hub multi-réseaux (200 m) — même logique que le widget. Retourne `nil` si mono-réseau / mono-arrêt.
    func hubStopsForSchedule(
        networkId: String,
        stopId: String,
        stopName: String,
        coordinate: CLLocationCoordinate2D? = nil
    ) async -> [BusStop]? {
        // Coords BDD via stop_id en priorité. Les lat/lon du favori / un fetch
        // par nom « Mairie » (limit 50) peuvent agréger Silly → 636/6214.
        struct StopRow: Decodable {
            let stopId: String
            let stopLat: Double?
            let stopLon: Double?
        }
        let rows: [StopRow] = (try? await SupabaseService.shared.fetch(
            from: "stops",
            query: ["network_id": "eq.\(networkId)", "stop_id": "eq.\(stopId)"],
            select: "stop_id,stop_lat,stop_lon",
            limit: 1
        )) ?? []
        let lat: Double
        let lon: Double
        if let me = rows.first, let meLat = me.stopLat, let meLon = me.stopLon {
            lat = meLat
            lon = meLon
        } else if let coordinate, CLLocationCoordinate2DIsValid(coordinate) {
            lat = coordinate.latitude
            lon = coordinate.longitude
        } else {
            return nil
        }

        let resolvedCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let hubRadius: CLLocationDistance = 200
        let anchor = BusStop(
            stopId: stopId,
            networkId: networkId,
            stopName: stopName,
            stopLat: lat,
            stopLon: lon,
            stopCode: nil,
            locationType: nil,
            parentStation: nil
        )

        let nearby: [BusStop]
        do {
            nearby = try await SupabaseService.shared.fetchBusStopsInHubRadius(
                coordinate: resolvedCoordinate,
                radiusMeters: hubRadius
            )
        } catch {
            return nil
        }
        guard !nearby.isEmpty else { return nil }

        let origin = CLLocation(latitude: lat, longitude: lon)
        let normalizedPrimary = SupabaseService.normalizedNetworkId(networkId)
        let anchorNameKey = Self.normalizedStopNameForGrouping(
            TimetableStopCity.displayStopName(stopName, city: nil)
        )
        var grouped = nearby.filter { stop in
            let dist = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
                .distance(from: origin)
            guard dist <= hubRadius else { return false }
            // Favoris / horaire : même libellé (Mairie KO2 + Mairie TOHM),
            // pas la Bibliothèque à 120 m.
            if !anchorNameKey.isEmpty {
                let stopKey = Self.normalizedStopNameForGrouping(
                    TimetableStopCity.displayStopName(stop.stopName, city: nil)
                )
                if stopKey != anchorNameKey {
                    let rawKey = Self.normalizedStopNameForGrouping(stop.stopName)
                    if rawKey != anchorNameKey && !rawKey.hasSuffix(" \(anchorNameKey)") {
                        return false
                    }
                }
            }
            return true
        }
        if !grouped.contains(where: {
            $0.stopId == stopId && SupabaseService.normalizedNetworkId($0.networkId) == normalizedPrimary
        }) {
            grouped.append(anchor)
        }

        var seen = Set<String>()
        let collocated = grouped.filter { stop in
            seen.insert("\(stop.networkId)|\(stop.stopId)").inserted
        }
        let uniqueNetworks = Set(collocated.map { SupabaseService.normalizedNetworkId($0.networkId) })
        guard collocated.count > 1 || uniqueNetworks.count > 1 else { return nil }
        // Ne pas `mergeStops` ici : rebuild complet de l’index France sur le MainActor
        // (via StopScheduleView à l’ouverture d’un arrêt) fige l’UI. Le hub est
        // déjà renvoyé au caller (`resolvedCollocatedStops`).
        return collocated
    }

    func collocatedStopsForSchedule(entry: StopTimeEntry, networkId: String) -> [BusStop]? {
        guard let stop = busStop(from: entry, networkId: networkId) else { return nil }
        return collocatedStopsForSchedule(for: stop)
    }

    func collocatedStopsForSchedule(mapStop: MapStopItem, networkId: String) -> [BusStop]? {
        collocatedStopsForSchedule(for: busStop(from: mapStop, networkId: networkId))
    }

    func busStop(from entry: StopTimeEntry, networkId: String) -> BusStop? {
        guard let stopId = entry.stopId else { return nil }
        let normalized = SupabaseService.normalizedNetworkId(networkId)
        if let match = stops.first(where: {
            $0.stopId == stopId && SupabaseService.normalizedNetworkId($0.networkId) == normalized
        }) {
            return match
        }
        guard let lat = entry.stops?.stopLat, let lon = entry.stops?.stopLon else { return nil }
        return BusStop(
            stopId: stopId,
            networkId: networkId,
            stopName: entry.displayName,
            stopLat: lat,
            stopLon: lon,
            stopCode: nil,
            locationType: nil,
            parentStation: nil
        )
    }

    func busStop(from mapStop: MapStopItem, networkId: String) -> BusStop {
        let normalized = SupabaseService.normalizedNetworkId(networkId)
        if let match = stops.first(where: {
            $0.stopId == mapStop.stopId && SupabaseService.normalizedNetworkId($0.networkId) == normalized
        }) {
            return match
        }
        return BusStop(
            stopId: mapStop.stopId,
            networkId: networkId,
            stopName: mapStop.stopName,
            stopLat: mapStop.stopLat,
            stopLon: mapStop.stopLon,
            stopCode: nil,
            locationType: nil,
            parentStation: nil
        )
    }

    nonisolated static func locationKey(lat: Double, lon: Double) -> String {
        let rlat = (lat * stopLocationScale).rounded() / stopLocationScale
        let rlon = (lon * stopLocationScale).rounded() / stopLocationScale
        return "\(rlat)|\(rlon)"
    }

    nonisolated static func normalizedStopNameForGrouping(_ raw: String) -> String {
        raw.folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
            .replacingOccurrences(of: "'", with: " ")
            .replacingOccurrences(of: "’", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func geographicPartitionKey(for stop: BusStop) -> String {
        let scale = 20.0
        let lat = (stop.stopLat * scale).rounded() / scale
        let lon = (stop.stopLon * scale).rounded() / scale
        return "\(lat)|\(lon)"
    }

    nonisolated private static func networkSortKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = trimmed.firstIndex(of: ":") else { return trimmed }
        return String(trimmed[..<idx])
    }

    private func networkSortKey(_ raw: String) -> String {
        Self.networkSortKey(raw)
    }

    private var collocatedRebuildGeneration = 0

    private func rebuildCollocatedStopGroups() {
        collocatedGroupByStopId = Self.buildCollocatedLookup(
            stops: stops,
            stopsByLocationKey: stopsByLocationKey
        )
    }

    /// Rebuild async — ne bloque pas la navigation (StopSchedule / plan interactif).
    private func scheduleCollocatedRebuild() {
        collocatedRebuildGeneration += 1
        let generation = collocatedRebuildGeneration
        let snapshotStops = stops
        let snapshotKeys = stopsByLocationKey
        Task.detached(priority: .utility) {
            let lookup = Self.buildCollocatedLookup(
                stops: snapshotStops,
                stopsByLocationKey: snapshotKeys
            )
            await MainActor.run {
                guard generation == CollocatedStopsIndex.shared.collocatedRebuildGeneration else { return }
                CollocatedStopsIndex.shared.applyCollocatedLookup(lookup)
            }
        }
    }

    private func applyCollocatedLookup(_ lookup: [String: [BusStop]]) {
        collocatedGroupByStopId = lookup
    }

    nonisolated private static func buildCollocatedLookup(
        stops: [BusStop],
        stopsByLocationKey: [String: [BusStop]]
    ) -> [String: [BusStop]] {
        let count = stops.count
        guard count > 0 else { return [:] }

        var parent = Array(0..<count)
        func find(_ index: Int) -> Int {
            var i = index
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            guard ra != rb else { return }
            parent[rb] = ra
        }

        let indexById = Dictionary(uniqueKeysWithValues: stops.enumerated().map { ($1.id, $0) })

        for bucket in stopsByLocationKey.values where bucket.count > 1 {
            guard let anchor = indexById[bucket[0].id] else { continue }
            for stop in bucket.dropFirst() {
                guard let idx = indexById[stop.id] else { continue }
                union(anchor, idx)
            }
        }

        var byNameAndArea: [String: [Int]] = [:]
        byNameAndArea.reserveCapacity(count / 4)
        for (index, stop) in stops.enumerated() {
            let name = normalizedStopNameForGrouping(stop.stopName)
            guard !name.isEmpty else { continue }
            let key = "\(name)|\(geographicPartitionKey(for: stop))"
            byNameAndArea[key, default: []].append(index)
        }

        let metersPerCell = 111_320.0 / stopLocationScale
        let searchCells = Int(ceil(collocatedMaxDistanceMeters / metersPerCell))

        for indices in byNameAndArea.values where indices.count > 1 {
            for index in indices {
                let stop = stops[index]
                let origin = CLLocation(latitude: stop.stopLat, longitude: stop.stopLon)
                let latCell = Int(floor(stop.stopLat * stopLocationScale))
                let lonCell = Int(floor(stop.stopLon * stopLocationScale))

                for latOffset in -searchCells...searchCells {
                    for lonOffset in -searchCells...searchCells {
                        let cellLat = Double(latCell + latOffset) / stopLocationScale
                        let cellLon = Double(lonCell + lonOffset) / stopLocationScale
                        let cellKey = locationKey(lat: cellLat, lon: cellLon)
                        guard let bucket = stopsByLocationKey[cellKey] else { continue }

                        for candidate in bucket {
                            guard normalizedStopNameForGrouping(candidate.stopName)
                                == normalizedStopNameForGrouping(stop.stopName)
                            else { continue }
                            guard let candidateIndex = indexById[candidate.id] else { continue }
                            guard find(index) != find(candidateIndex) else { continue }

                            let distance = origin.distance(
                                from: CLLocation(latitude: candidate.stopLat, longitude: candidate.stopLon)
                            )
                            guard distance <= collocatedMaxDistanceMeters else { continue }
                            union(index, candidateIndex)
                        }
                    }
                }
            }
        }

        var grouped: [Int: [BusStop]] = [:]
        grouped.reserveCapacity(count / 2)
        for index in 0..<count {
            grouped[find(index), default: []].append(stops[index])
        }

        var lookup: [String: [BusStop]] = [:]
        lookup.reserveCapacity(count)
        for group in grouped.values {
            let sorted = group.sorted { networkSortKey($0.networkId) < networkSortKey($1.networkId) }
            for stop in sorted {
                lookup[stop.id] = sorted
            }
        }
        return lookup
    }
}

// MARK: - CONNECT+ supporters

struct ConnectPlusSupporter: Identifiable, Decodable, Hashable {
    let supporterId: String?
    let firstName: String?
    let lastNameInitial: String?
    /// Date d'adhésion CONNECT+ (plus récent = plus grand). Optionnel si l’ancienne RPC ne la renvoie pas.
    let joinedAt: Date?

    var id: String {
        supporterId ?? "\(firstName ?? "")|\(lastNameInitial ?? "")"
    }

    /// Prénom complet + initiale du nom (ex. « Jean D. »).
    var displayName: String {
        let first = firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let initial = lastNameInitial?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(1)
            .uppercased() ?? ""
        if !first.isEmpty, !initial.isEmpty {
            return "\(first) \(initial)."
        }
        if !first.isEmpty { return first }
        if !initial.isEmpty { return "\(initial)." }
        return "Membre"
    }

    /// Dernier inscrit en premier.
    static func newestFirst(_ lhs: ConnectPlusSupporter, _ rhs: ConnectPlusSupporter) -> Bool {
        switch (lhs.joinedAt, rhs.joinedAt) {
        case let (l?, r?): return l > r
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return false
        }
    }
}
