#!/usr/bin/env python3
"""Exercise production stop-favorite publication with delayed metadata and account changes."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


source = (root / 'Core/FavoritesStore.swift').read_text()
fixture = r'''
import Foundation
// MODEL
enum IDFMTransportSource {
    static func matches(_ id: String) -> Bool { id.uppercased() == "IDFM" }
    static let network = (networkId: "IDFM", networkName: "Île-de-France Mobilités")
}
enum TimetableStopCity {
    static func displayStopName(_ name: String, city: String?) -> String { name }
}
@MainActor final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var currentUser: User? = User(id: "first")
}
@MainActor final class SupabaseService {
    struct FavoriteStopRow { let networkId: String; let stopId: String; let stopName: String }
    struct FavoriteStopMeta { var city: String?; var stopName: String? }
    static let shared = SupabaseService()
    let rows = [FavoriteStopRow(networkId: "IDFM", stopId: "32121", stopName: "Ancien libellé")]
    var duringMetadata: (() -> Void)?
    var metadata: [String: FavoriteStopMeta] = [:]
    func fetchFavoriteStops(userId: String) async throws -> [FavoriteStopRow] { rows }
    func fetchCitiesForFavoriteStops(_ rows: [FavoriteStopRow]) async -> [String: FavoriteStopMeta] {
        duringMetadata?()
        return metadata
    }
}
@MainActor final class Subject {
    var stops: [FavoriteStop] = []
    func save() {}
    func fetchNetworkNames(for ids: Set<String>) async -> [String: String] { [:] }
    // METHODS
}
@main struct Tests {
    @MainActor static func main() async {
        let api = SupabaseService.shared
        let subject = Subject()
        let key = "IDFM-32121"
        let metadata = [key: SupabaseService.FavoriteStopMeta(city: "Vincennes", stopName: "Bérault")]
        subject.replaceFromServer(api.rows, metaMap: metadata)
        precondition(subject.stops[0].city == "Vincennes" && subject.stops[0].stopName == "Bérault")
        precondition(subject.stops[0].networkName == "Île-de-France Mobilités")
        subject.replaceFromServer(api.rows)
        precondition(subject.stops[0].city == "Vincennes" && subject.stops[0].stopName == "Bérault",
                     "A pending or failed optional refresh must retain known IDFM metadata")
        subject.replaceFromServer(api.rows, metaMap: [key: .init(city: "Ville actualisée", stopName: "Arrêt actualisé")])
        precondition(subject.stops[0].city == "Ville actualisée" && subject.stops[0].stopName == "Arrêt actualisé")
        subject.replaceFromServer([])
        precondition(subject.stops.isEmpty, "Metadata retention must not restore a removed favorite")
        let other = [SupabaseService.FavoriteStopRow(networkId: "OTHER", stopId: "32121", stopName: "Autre arrêt")]
        subject.replaceFromServer(other, metaMap: ["OTHER-32121": .init(city: "Autre ville", stopName: nil)])
        subject.replaceFromServer(other)
        precondition(subject.stops[0].city == nil && subject.stops[0].stopName == "Autre arrêt",
                     "Other networks retain their existing replacement semantics")
        api.metadata = metadata
        api.duringMetadata = {
            precondition(subject.stops.map(\.stopId) == ["32121"], "Publish saved stops before optional API metadata")
        }
        await subject.syncFromServer()
        precondition(subject.stops[0].stopName == "Bérault")
        api.duringMetadata = { subject.stops = [] }
        await subject.syncFromServer()
        precondition(subject.stops.isEmpty, "A removal during metadata loading must not be undone")
        api.duringMetadata = {
            AuthStore.shared.currentUser = .init(id: "second")
            subject.stops = []
        }
        await subject.syncFromServer()
        precondition(subject.stops.isEmpty, "Account changes must discard the previous account's metadata response")
        print("PASS IDFM stop favorites: metadata, optional refresh, immediate publication, removals and account isolation")
    }
}
'''
fixture = fixture.replace('// MODEL', (root.parent / 'TUMShared/FavoriteStop.swift').read_text())
fixture = fixture.replace('// METHODS', '\n'.join(block(source, marker) for marker in [
    'func replaceFromServer(', 'func enrichMetadata(', 'func syncFromServer() async'
]))
with tempfile.TemporaryDirectory(prefix='tum-idfm-favorites-store-') as directory:
    temp = Path(directory)
    swift = temp / 'Tests.swift'
    swift.write_text(fixture)
    binary = temp / 'tests'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'modules'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)
