import SwiftUI
import UIKit

/// Couleur de marque des cartes réseau — aligné BusConnect-RN (`networkBrandColor` + `toneNetworkCardColor`).
enum NetworkBrandColor {
    static let fallbackCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    static let favoriteStar = Color(red: 250 / 255, green: 158 / 255, blue: 0 / 255)

    private static let cacheVersion = "v7-logo-primary"
    private static let cache = NSCache<NSString, UIColor>()
    private static let diskDefaultsKeyPrefix = "NetworkBrandColor.v7."
    private static let staticColors: [String: String] = [
        "star": "#008CD0",
        "tbm": "#5C2D91",
        "filbleu": "#E2001A",
        "irigo": "#009639",
        "keol": "#E30613",
        "rtm": "#009FE3",
        "bibus": "#006DB6",
        "setram": "#E30613",
        "sankeo": "#009FE3",
        "aleop": "#006633",
        "tohm": "#6B5B4B",
        "axo": "#10A651",
        "hopla": "#009FE3",
        "tic": "#0B4F8A",
        "tub": "#E2001A",
        "cap": "#009FE3",
        "mobi": "#0072BC",
        "pas": "#009639",
        "toc": "#006DB6",
        "tadao": "#1A1A1A",
        "lebus": "#009FE3",
        "lebussud": "#009639",
        "dkbus": "#006DB6",
        "evolity": "#E2001A",
        "airemob": "#009FE3",
        "azururbain": "#0072BC",
        "busazur": "#E30613",
        "agglo18": "#006633",
        "60om": "#0B4F8A",
        "60im": "#0B4F8A",
        "01-corobvs": "#006DB6",
        "ko2": "#009FE3",
        "kiceo": "#006633",
        "lia": "#E2001A",
        "rio4": "#0072BC",
        "rta02": "#009639",
        "sablonsbus": "#E91E8C",
        "stas": "#E30613",
        "trio1": "#0A2540",
        "trio": "#0A2540",
        "trio-3": "#0A2540",
        "trio-1": "#0A2540",
        "tussenlis": "#006DB6",
        "vikibus": "#009639",
        "ile": "#0072BC",
        "lelibellule": "#009639",
        "sncf": "#0088CE",
    ]

    /// Fallback synchrone (avant extraction logo).
    static func resolveKnown(networkId: String, networkName: String?) -> Color {
        if let hex = fallbackStaticHex(networkId: networkId, networkName: networkName, logoURL: BusNetwork.logoURL(for: networkId)),
           let color = Color(hex: hex) {
            return color
        }
        return fallbackCyan
    }

    /// Couleur de carte déjà en cache mémoire ou disque (lookup synchrone).
    static func cachedCardColor(
        networkId: String,
        networkName: String?,
        isDarkMode: Bool
    ) -> Color? {
        guard let base = cachedBrandUIColor(networkId: networkId, networkName: networkName) else {
            return nil
        }
        let adjusted = isDarkMode ? darken(base, by: 0.1) : base
        return Color(toneCardUIColor(adjusted, isDarkMode: isDarkMode))
    }

    /// Couleur initiale synchrone : cache (mémoire/disque) → extraction logo déjà décodé → cyan.
    /// Ne force plus les couleurs statiques (ce ne sont pas les primaires du logo).
    static func initialCardColor(
        networkId: String,
        networkName: String?,
        isDarkMode: Bool
    ) -> Color {
        if let cached = cachedCardColor(
            networkId: networkId,
            networkName: networkName,
            isDarkMode: isDarkMode
        ) {
            return cached
        }

        let logoURL = BusNetwork.logoURL(for: networkId)
        // Si le logo est déjà en mémoire, extraire tout de suite (couleur primaire stable).
        if let image = LogoFileLoader.cachedDecodedImage(from: logoURL),
           let extracted = extractAccentColor(from: image) {
            storeBrandColor(extracted, networkId: networkId, networkName: networkName, persist: true)
            let adjusted = isDarkMode ? darken(extracted, by: 0.1) : extracted
            return Color(toneCardUIColor(adjusted, isDarkMode: isDarkMode))
        }

        // Placeholder uniquement — `resolveCardColor` charge le logo et extrait la primaire.
        return Color(toneCardUIColor(UIColor(fallbackCyan), isDarkMode: isDarkMode))
    }

    /// Couleur de fond des cartes réseau (tonifiée + assombrie en dark).
    static func resolveCardColor(
        networkId: String,
        networkName: String?,
        isDarkMode: Bool
    ) async -> Color {
        let base = await resolveBrandUIColor(networkId: networkId, networkName: networkName)
        let adjusted = isDarkMode ? darken(base, by: 0.1) : base
        return Color(toneCardUIColor(adjusted, isDarkMode: isDarkMode))
    }

    static func clearCache() {
        cache.removeAllObjects()
    }

    // MARK: - Resolution

    private static func resolveBrandUIColor(networkId: String, networkName: String?) async -> UIColor {
        if let cached = cachedBrandUIColor(networkId: networkId, networkName: networkName) {
            return cached
        }

        let logoURL = BusNetwork.logoURL(for: networkId)

        // Source de vérité : couleur primaire extraite du logo.
        if let extracted = await Task.detached(priority: .utility, operation: {
            guard let image = LogoFileLoader.uiImage(from: logoURL) else { return nil as UIColor? }
            return extractAccentColor(from: image)
        }).value {
            storeBrandColor(extracted, networkId: networkId, networkName: networkName, persist: true)
            return extracted
        }

        // Fallback session uniquement (pas de disque) — on retentera l’extraction au prochain lancement.
        let key = cacheKey(networkId: networkId, networkName: networkName)
        if let hex = fallbackStaticHex(networkId: networkId, networkName: networkName, logoURL: logoURL),
           let color = UIColor(hex: hex) {
            cache.setObject(color, forKey: key as NSString)
            return color
        }

        let fallback = UIColor(fallbackCyan)
        cache.setObject(fallback, forKey: key as NSString)
        return fallback
    }

    private static func cachedBrandUIColor(networkId: String, networkName: String?) -> UIColor? {
        let key = cacheKey(networkId: networkId, networkName: networkName)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        if let disk = loadDiskColor(forKey: key) {
            cache.setObject(disk, forKey: key as NSString)
            return disk
        }
        return nil
    }

    private static func storeBrandColor(
        _ color: UIColor,
        networkId: String,
        networkName: String?,
        persist: Bool
    ) {
        let key = cacheKey(networkId: networkId, networkName: networkName)
        cache.setObject(color, forKey: key as NSString)
        if persist {
            saveDiskColor(color, forKey: key)
        }
    }

    /// Précharge les couleurs primaires (logos) pour un affichage stable dès le 1er frame.
    static func prefetch(networks: [BusNetwork]) async {
        await withTaskGroup(of: Void.self) { group in
            for network in networks {
                group.addTask {
                    _ = await resolveBrandUIColor(
                        networkId: network.networkId,
                        networkName: network.networkName
                    )
                }
            }
        }
    }

    private static func diskDefaultsKey(forKey key: String) -> String {
        diskDefaultsKeyPrefix + key
    }

    private static func loadDiskColor(forKey key: String) -> UIColor? {
        guard let hex = UserDefaults.standard.string(forKey: diskDefaultsKey(forKey: key)) else {
            return nil
        }
        return UIColor(hex: hex)
    }

    private static func saveDiskColor(_ color: UIColor, forKey key: String) {
        guard let hex = hexString(from: color) else { return }
        UserDefaults.standard.set(hex, forKey: diskDefaultsKey(forKey: key))
    }

    private static func hexString(from color: UIColor) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()),
            Int((g * 255).rounded()),
            Int((b * 255).rounded())
        )
    }

    private static func cacheKey(networkId: String, networkName: String?) -> String {
        "\(cacheVersion)|\(normalize(networkId))|\(normalize(networkName ?? ""))"
    }

    private static func fallbackStaticHex(
        networkId: String,
        networkName: String?,
        logoURL: URL?
    ) -> String? {
        var keys: [String] = []
        let push: (String?) -> Void = { raw in
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let key = normalize(raw)
            if !key.isEmpty, !keys.contains(key) {
                keys.append(key)
            }
        }

        if let logoURL {
            push((logoURL.deletingPathExtension().lastPathComponent))
        }
        push(networkName)
        if let networkName {
            push(networkName.split(whereSeparator: \.isWhitespace).first.map(String.init))
        }
        push(networkId)

        for key in keys {
            if let hit = lookupStatic(key) {
                return hit
            }
        }
        return nil
    }

    private static func lookupStatic(_ key: String) -> String? {
        guard !key.isEmpty else { return nil }
        if let exact = staticColors[key] { return exact }

        let aliases = staticColors.keys.sorted { $0.count > $1.count }
        for alias in aliases {
            if keyMatchesAlias(key, alias: alias) {
                return staticColors[alias]
            }
        }
        return nil
    }

    private static func keyMatchesAlias(_ key: String, alias: String) -> Bool {
        guard !key.isEmpty, !alias.isEmpty else { return false }
        if key == alias { return true }
        guard key.hasPrefix(alias) else { return false }
        let nextIndex = key.index(key.startIndex, offsetBy: alias.count)
        guard nextIndex < key.endIndex else { return true }
        let next = key[nextIndex]
        return next == "-" || next == "_" || next.isNumber
    }

    private static func normalize(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: "&", with: "et")
            .replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "-{2,}", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: - Accent extraction (Android NetworkLogoProcessor.extractAccentColor)

    private static func extractAccentColor(from image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var bucketWeights: [Int: Double] = [:]
        var bucketSums: [Int: (r: Int64, g: Int64, b: Int64, count: Int64)] = [:]
        let step = max(1, min(width, height) / 64)

        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let i = (y * width + x) * 4
                let a = Int(pixels[i + 3])
                if a >= 200 {
                    let r = Int(pixels[i])
                    let g = Int(pixels[i + 1])
                    let b = Int(pixels[i + 2])

                    if r >= 245 && g >= 245 && b >= 245 {
                        x += step
                        continue
                    }

                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    let chroma = maxC - minC
                    let value = CGFloat(maxC) / 255
                    let saturation = maxC == 0 ? 0 : CGFloat(chroma) / CGFloat(maxC)

                    if chroma < 15 && maxC > 80 {
                        x += step
                        continue
                    }
                    if saturation < 0.08 && value > 0.25 && !(b >= r && b >= g && b - r > 5) {
                        x += step
                        continue
                    }

                    var hue = rgbHue(r: r, g: g, b: b)
                    var weight = (0.35 + Double(saturation)) * (0.5 + Double(value))

                    if value < 0.35 && b >= r && b >= g && b - r > 5 {
                        hue = 210
                        weight *= 1.5
                    }

                    let bucket = (Int(hue) / 15) * 15
                    bucketWeights[bucket, default: 0] += weight
                    var sums = bucketSums[bucket] ?? (0, 0, 0, 0)
                    sums.r += Int64(r)
                    sums.g += Int64(g)
                    sums.b += Int64(b)
                    sums.count += 1
                    bucketSums[bucket] = sums
                }
                x += step
            }
            y += step
        }

        guard
            let bestBucket = bucketWeights.max(by: { $0.value < $1.value })?.key,
            let sums = bucketSums[bestBucket],
            sums.count > 0
        else { return nil }

        let r = CGFloat(sums.r / sums.count) / 255
        let g = CGFloat(sums.g / sums.count) / 255
        let b = CGFloat(sums.b / sums.count) / 255
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    private static func rgbHue(r: Int, g: Int, b: Int) -> CGFloat {
        let rf = CGFloat(r) / 255
        let gf = CGFloat(g) / 255
        let bf = CGFloat(b) / 255
        let maxC = max(rf, max(gf, bf))
        let minC = min(rf, min(gf, bf))
        let delta = maxC - minC
        guard delta > 0.0001 else { return 0 }

        let hue: CGFloat
        if maxC == rf {
            var h = (gf - bf) / delta
            if h < 0 { h += 6 }
            hue = h
        } else if maxC == gf {
            hue = (bf - rf) / delta + 2
        } else {
            hue = (rf - gf) / delta + 4
        }
        return hue * 60
    }

    // MARK: - Toning (routeColors.toneNetworkCardColor)

    private static func toneCardUIColor(_ color: UIColor, isDarkMode: Bool) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }

        let luminance = (0.299 * r + 0.587 * g + 0.114 * b)
        let isBrightYellow =
            luminance > 0.58 && g >= r && g >= b && (g - min(r, b)) > (18 / 255)

        var darkenAmount: CGFloat = isDarkMode ? 0.05 : 0.08
        var desaturateAmount: CGFloat = 0

        if isBrightYellow {
            darkenAmount += isDarkMode ? 0.08 : 0.12
            desaturateAmount = isDarkMode ? 0.12 : 0.18
        } else if luminance > 0.68 {
            darkenAmount += isDarkMode ? 0.05 : 0.08
            desaturateAmount = isDarkMode ? 0.06 : 0.1
        } else if luminance > 0.52 {
            darkenAmount += isDarkMode ? 0.02 : 0.03
            desaturateAmount = isDarkMode ? 0.02 : 0.04
        }

        var toned = darken(color, by: darkenAmount)
        if desaturateAmount > 0 {
            toned = desaturate(toned, by: desaturateAmount)
        }
        return toned
    }

    private static func darken(_ color: UIColor, by amount: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        let clamped = max(0, min(1, amount))
        return UIColor(
            red: max(0, r * (1 - clamped)),
            green: max(0, g * (1 - clamped)),
            blue: max(0, b * (1 - clamped)),
            alpha: a
        )
    }

    private static func desaturate(_ color: UIColor, by amount: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        let gray = 0.299 * r + 0.587 * g + 0.114 * b
        let mix = max(0, min(1, amount))
        return UIColor(
            red: r + (gray - r) * mix,
            green: g + (gray - g) * mix,
            blue: b + (gray - b) * mix,
            alpha: a
        )
    }
}

private extension UIColor {
    convenience init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&int), hex.count == 6 else { return nil }
        let r = CGFloat((int >> 16) & 0xFF) / 255
        let g = CGFloat((int >> 8) & 0xFF) / 255
        let b = CGFloat(int & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
