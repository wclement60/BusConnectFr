import Foundation
import CryptoKit

/// Télécharge et met en cache les PDF Cityway **uniquement à l'ouverture**.
/// Cache borné (taille, nombre, durée) avec purge automatique — ne risque pas de saturer le téléphone.
final class CitywayPDFCache {
    static let shared = CitywayPDFCache()

    /// Plafond total du cache (~15 PDF Corolis à ~1,8 Mo).
    private static let maxTotalBytes: Int64 = 50 * 1024 * 1024
    /// Nombre max de fiches conservées.
    private static let maxFileCount = 12
    /// Durée de vie d'une fiche en cache.
    private static let maxAge: TimeInterval = 7 * 24 * 3600

    private let session: URLSession
    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let lock = NSLock()
    private var inflight: [String: Task<URL, Error>] = [:]

    private init(session: URLSession = .shared) {
        self.session = session
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDirectory = base.appendingPathComponent("cityway-pdfs", isDirectory: true)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        purgeStaleEntries()
    }

    /// Espace disque actuellement utilisé par le cache (informatif).
    var usedBytes: Int64 {
        cacheEntries().reduce(0) { $0 + $1.size }
    }

    /// `true` si le PDF est déjà présent localement.
    func isCached(_ remoteURL: URL) -> Bool {
        fileManager.fileExists(atPath: localFileURL(for: remoteURL).path)
    }

    /// Retourne le fichier local s'il existe, sinon le télécharge (dédupliqué si appel concurrent).
    func fetch(_ remoteURL: URL) async throws -> URL {
        let destination = localFileURL(for: remoteURL)
        if fileManager.fileExists(atPath: destination.path) {
            touch(destination)
            purgeStaleEntries(keeping: destination)
            return destination
        }

        let key = cacheKey(for: remoteURL)
        if let existing = inflightTask(for: key) {
            return try await existing.value
        }

        let task = Task<URL, Error> {
            defer { removeInflightTask(for: key) }

            // Libère de la place avant un gros téléchargement.
            purgeStaleEntries()

            let (tempURL, response) = try await session.download(from: remoteURL)
            defer { try? fileManager.removeItem(at: tempURL) }

            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw CitywayPDFCacheError.http(http.statusCode)
            }

            if fileManager.fileExists(atPath: destination.path) {
                try? fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: tempURL, to: destination)
            purgeStaleEntries(keeping: destination)
            return destination
        }

        setInflightTask(task, for: key)
        return try await task.value
    }

    // MARK: - Purge

    /// Supprime les entrées expirées puis les plus anciennes si le cache dépasse les limites.
    private func purgeStaleEntries(keeping preserved: URL? = nil) {
        let now = Date()
        var entries = cacheEntries()

        for entry in entries where entry.url != preserved {
            if now.timeIntervalSince(entry.modified) > Self.maxAge {
                try? fileManager.removeItem(at: entry.url)
            }
        }

        entries = cacheEntries().filter { $0.url != preserved }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }

        // Les moins récemment consultés partent en premier (LRU).
        let sorted = entries.sorted { $0.modified < $1.modified }
        for entry in sorted {
            guard entries.count > Self.maxFileCount || total > Self.maxTotalBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
            entries.removeAll { $0.url == entry.url }
        }
    }

    // MARK: - Private

    private struct CacheEntry {
        let url: URL
        let size: Int64
        let modified: Date
    }

    private func cacheEntries() -> [CacheEntry] {
        guard
            let names = try? fileManager.contentsOfDirectory(atPath: cacheDirectory.path)
        else { return [] }

        return names.compactMap { name in
            let url = cacheDirectory.appendingPathComponent(name)
            guard
                let attrs = try? fileManager.attributesOfItem(atPath: url.path),
                let size = attrs[.size] as? Int64
            else { return nil }
            let modified = (attrs[.modificationDate] as? Date) ?? .distantPast
            return CacheEntry(url: url, size: size, modified: modified)
        }
    }

    private func localFileURL(for remoteURL: URL) -> URL {
        cacheDirectory.appendingPathComponent(cacheKey(for: remoteURL)).appendingPathExtension("pdf")
    }

    private func cacheKey(for remoteURL: URL) -> String {
        let digest = SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func touch(_ url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func inflightTask(for key: String) -> Task<URL, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return inflight[key]
    }

    private func setInflightTask(_ task: Task<URL, Error>, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        inflight[key] = task
    }

    private func removeInflightTask(for key: String) {
        lock.lock()
        defer { lock.unlock() }
        inflight.removeValue(forKey: key)
    }
}

enum CitywayPDFCacheError: LocalizedError {
    case http(Int)
    case invalidPDF

    var errorDescription: String? {
        switch self {
        case .http(let code):
            return "Téléchargement impossible (HTTP \(code))."
        case .invalidPDF:
            return "Le fichier reçu n'est pas un PDF valide."
        }
    }
}
