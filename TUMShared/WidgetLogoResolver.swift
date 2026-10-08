import Foundation
#if canImport(UIKit)
import UIKit
import ImageIO
#endif

/// Résout les logos réseau pour WidgetKit :
/// App Group (`logo_url`) → fetch Supabase si besoin → cache disque → download.
enum WidgetLogoResolver {
    private static let imageCache = NSCache<NSString, UIImage>()

    static func networkLogoURL(for networkId: String) -> URL? {
        if let url = BusNetwork.logoURL(for: networkId) { return url }
        // Processus widget : pas de registre mémoire app → fetch + persistance App Group.
        return fetchAndCacheLogoURL(networkId: networkId)
    }

    /// Récupère `networks.logo_url` (anon) et l’écrit dans l’App Group.
    private static func fetchAndCacheLogoURL(networkId: String) -> URL? {
        let trimmed = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(
            string: Config.supabaseURL + "/rest/v1/networks"
        )
        components?.queryItems = [
            URLQueryItem(name: "select", value: "network_id,logo_url"),
            URLQueryItem(name: "network_id", value: "eq.\(trimmed)"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue(
            "Bearer \(Config.supabaseAnonKey)",
            forHTTPHeaderField: "Authorization"
        )
        request.timeoutInterval = 8

        guard
            let (data, response) = try? URLSession.shared.synchronousData(for: request),
            let http = response as? HTTPURLResponse,
            (200...299).contains(http.statusCode),
            let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            let raw = rows.first?["logo_url"] as? String,
            let logoURL = BusNetwork.remoteLogoURL(from: raw)
        else { return nil }

        RemoteLogoRegistry.register(networkId: trimmed, url: logoURL)
        return logoURL
    }

    #if canImport(UIKit)
    /// Version légère pour WidgetKit : miniature ImageIO, pas de chargement 4K,
    /// pas de knockingOutLightBackground (trop gourmand en RAM).
    static func networkLogoImage(
        for networkId: String,
        maxPointSize: CGFloat = 22,
        displayScale: CGFloat = 2,
        darkMode: Bool = false
    ) -> UIImage? {
        let scale = max(2, min(displayScale, 3))
        // 2× le besoin écran pour un rendu net (évite le flou retina)
        let maxPixel = max(64, Int(ceil(maxPointSize * scale * 2)))
        let cacheKey = "\(networkId)|\(maxPixel)|\(scale)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }
        guard let url = networkLogoURL(for: networkId) else { return nil }
        // Remote : fichier App Group si déjà téléchargé par l’app, sinon sync léger.
        let resolved: URL
        if url.isFileURL {
            resolved = url
        } else if let cached = LogoFileLoader.cachedRemoteFileURL(for: url) {
            resolved = cached
        } else {
            // Warm cache disque (Data sync) puis relire le fichier local.
            _ = LogoFileLoader.uiImage(from: url)
            resolved = LogoFileLoader.cachedRemoteFileURL(for: url) ?? url
        }
        guard let image = lightweightThumbnail(url: resolved, maxPixel: maxPixel, scale: scale) else {
            return nil
        }
        imageCache.setObject(image, forKey: cacheKey)
        return image
    }

    /// PNG pré-rendu pour le widget (identique header + lignes).
    static func networkLogoPNG(
        for networkId: String,
        maxPointSize: CGFloat = 28,
        displayScale: CGFloat = 3,
        darkMode: Bool = false
    ) -> Data? {
        networkLogoImage(
            for: networkId,
            maxPointSize: maxPointSize,
            displayScale: displayScale,
            darkMode: darkMode
        )?.pngData()
    }

    /// Miniature via ImageIO — ne décode jamais le bitmap 4K en mémoire.
    private static func lightweightThumbnail(url: URL, maxPixel: Int, scale: CGFloat) -> UIImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "svg" {
            return thumbnailFromSVGEmbeddedRaster(url: url, maxPixel: maxPixel, scale: scale)
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            guard let full = UIImage(contentsOfFile: url.path) else { return nil }
            return downscale(full, maxPixel: maxPixel, scale: scale)
        }
        return thumbnail(from: source, maxPixel: maxPixel, scale: scale)
    }

    private static func thumbnailFromSVGEmbeddedRaster(url: URL, maxPixel: Int, scale: CGFloat) -> UIImage? {
        guard
            let xml = try? String(contentsOf: url, encoding: .utf8),
            let range = xml.range(of: "base64,", options: .caseInsensitive)
        else { return nil }
        let payload = xml[range.upperBound...]
            .prefix(while: { !$0.isWhitespace && $0 != "\"" && $0 != "'" })
        guard let data = Data(base64Encoded: String(payload)) else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(from: source, maxPixel: maxPixel, scale: scale)
    }

    private static func thumbnail(from source: CGImageSource, maxPixel: Int, scale: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }

    private static func downscale(_ image: UIImage, maxPixel: Int, scale: CGFloat) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let longest = max(cg.width, cg.height)
        guard longest > maxPixel else {
            return UIImage(cgImage: cg, scale: scale, orientation: .up)
        }
        let factor = CGFloat(maxPixel) / CGFloat(longest)
        let size = CGSize(width: CGFloat(cg.width) * factor, height: CGFloat(cg.height) * factor)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let out = rendered.cgImage else { return rendered }
        return UIImage(cgImage: out, scale: scale, orientation: .up)
    }
    #endif
}

private extension URLSession {
    /// Fetch sync léger pour WidgetKit (timeline / snapshot).
    func synchronousData(for request: URLRequest) throws -> (Data, URLResponse) {
        let box = SynchronousBox()
        let task = dataTask(with: request) { data, response, error in
            box.finish(data: data, response: response, error: error)
        }
        task.resume()
        box.wait()
        if let error = box.error { throw error }
        guard let data = box.data, let response = box.response else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }
}

private final class SynchronousBox: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var _data: Data?
    private var _response: URLResponse?
    private var _error: Error?

    var data: Data? {
        lock.lock(); defer { lock.unlock() }
        return _data
    }
    var response: URLResponse? {
        lock.lock(); defer { lock.unlock() }
        return _response
    }
    var error: Error? {
        lock.lock(); defer { lock.unlock() }
        return _error
    }

    func finish(data: Data?, response: URLResponse?, error: Error?) {
        lock.lock()
        _data = data
        _response = response
        _error = error
        lock.unlock()
        semaphore.signal()
    }

    func wait() {
        _ = semaphore.wait(timeout: .now() + 10)
    }
}
