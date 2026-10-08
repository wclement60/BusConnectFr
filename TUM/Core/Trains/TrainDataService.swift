import Foundation

/// Charge et met en cache les donnees SNCF depuis le bucket Storage public.
/// - Index lignes + index gares : caches en memoire pour la session (fallback disque hors-ligne).
/// - Detail par ligne : cache memoire (NSCache) + cache disque (dossier Caches).
/// Le cache disque des lignes est invalide quand `generatedAt` de l'index change.
actor TrainDataService {
    static let shared = TrainDataService()
    private init() {}

    enum TrainDataError: LocalizedError {
        case http(Int)
        case offline
        var errorDescription: String? {
            switch self {
            case .http(let code): return "Erreur reseau (HTTP \(code))"
            case .offline: return "Donnees SNCF indisponibles hors-ligne"
            }
        }
    }

    private let base = Config.sncfDataBaseURL
    private let decoder = JSONDecoder()
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: cfg)
    }()

    private var linesIndex: SncfLinesIndex?
    private var stationsIndex: SncfStationsIndex?
    private var lineCache: [String: SncfLineDetail] = [:]
    private var currentVersion: String?

    private let versionKey = "sncf_data_version"

    /// Precharge l'index gares depuis le cache disque (instantane) puis reseau en arriere-plan.
    func warmup() async throws {
        _ = try await loadStationsIndex()
    }

    // MARK: - Index lignes

    func loadLinesIndex() async throws -> SncfLinesIndex {
        if let cached = linesIndex { return cached }
        if let disk: SncfLinesIndex = loadFromDisk(name: "sncf_lines.json") {
            linesIndex = disk
            Task { try? await self.fetchLinesIndexFromNetwork() }
            return disk
        }
        return try await fetchLinesIndexFromNetwork()
    }

    private func fetchLinesIndexFromNetwork() async throws -> SncfLinesIndex {
        let url = URL(string: "\(base)/sncf_lines.json")!
        let (data, index): (Data, SncfLinesIndex) = try await fetch(url)
        linesIndex = index
        await applyVersion(index.generatedAt)
        writeDisk(cacheDir.appendingPathComponent("sncf_lines.json"), data)
        return index
    }

    // MARK: - Index gares

    func loadStationsIndex() async throws -> SncfStationsIndex {
        if let cached = stationsIndex { return cached }
        if let disk: SncfStationsIndex = loadFromDisk(name: "sncf_stations.json") {
            stationsIndex = disk
            Task { try? await self.fetchStationsIndexFromNetwork() }
            return disk
        }
        return try await fetchStationsIndexFromNetwork()
    }

    private func fetchStationsIndexFromNetwork() async throws -> SncfStationsIndex {
        let url = URL(string: "\(base)/sncf_stations.json")!
        let (data, index): (Data, SncfStationsIndex) = try await fetch(url)
        stationsIndex = index
        writeDisk(cacheDir.appendingPathComponent("sncf_stations.json"), data)
        return index
    }

    // MARK: - Detail ligne

    func loadLineDetail(hash: String) async throws -> SncfLineDetail {
        if let cached = lineCache[hash] { return cached }
        if let disk: SncfLineDetail = loadLineFromDisk(hash: hash) {
            lineCache[hash] = disk
            return disk
        }
        let url = URL(string: "\(base)/lines/\(hash).json")!
        let (data, detail): (Data, SncfLineDetail) = try await fetch(url)
        lineCache[hash] = detail
        writeDisk(linesCacheDir.appendingPathComponent("\(hash).json"), data)
        return detail
    }

    /// Charge plusieurs lignes en parallele avec concurrence limitee.
    func loadLineDetails(hashes: [String], maxConcurrent: Int = 6) async -> [String: SncfLineDetail] {
        let unique = Array(Set(hashes))
        guard !unique.isEmpty else { return [:] }

        var result: [String: SncfLineDetail] = [:]
        var index = 0
        await withTaskGroup(of: (String, SncfLineDetail?).self) { group in
            func spawnNext() {
                guard index < unique.count else { return }
                let h = unique[index]
                index += 1
                group.addTask {
                    let detail = try? await TrainDataService.shared.loadLineDetail(hash: h)
                    return (h, detail)
                }
            }
            let workers = min(maxConcurrent, unique.count)
            for _ in 0..<workers { spawnNext() }
            for await (h, detail) in group {
                if let detail { result[h] = detail }
                spawnNext()
            }
        }
        return result
    }

    // MARK: - Versioning / invalidation cache disque

    private func applyVersion(_ version: String?) async {
        guard let version else { return }
        let stored = UserDefaults.standard.string(forKey: versionKey)
        if stored != version {
            clearLinesDiskCache()
            lineCache.removeAll()
            UserDefaults.standard.set(version, forKey: versionKey)
        }
        currentVersion = version
    }

    // MARK: - Reseau

    private func fetch<T: Decodable>(_ url: URL) async throws -> (Data, T) {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TrainDataError.http(http.statusCode)
        }
        return (data, try decoder.decode(T.self, from: data))
    }

    // MARK: - Cache disque

    private var cacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("sncf", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var linesCacheDir: URL {
        let dir = cacheDir.appendingPathComponent("lines", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func writeDisk(_ dest: URL, _ data: Data) {
        try? data.write(to: dest, options: .atomic)
    }

    private func loadFromDisk<T: Decodable>(name: String) -> T? {
        let dest = cacheDir.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: dest) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func loadLineFromDisk(hash: String) -> SncfLineDetail? {
        let dest = linesCacheDir.appendingPathComponent("\(hash).json")
        guard let data = try? Data(contentsOf: dest) else { return nil }
        return try? decoder.decode(SncfLineDetail.self, from: data)
    }

    private func clearLinesDiskCache() {
        try? FileManager.default.removeItem(at: linesCacheDir)
    }
}
