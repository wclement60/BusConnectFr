// Combined by the runner with value-model stubs; networking/parsing use production code.
@main private struct IDFMPrimLiveCheck {
    static func main() async {
        guard CommandLine.arguments.count == 2,
              let endpoint = URL(string: CommandLine.arguments[1]), endpoint.scheme == "https" else {
            print("Expected an HTTPS proxy endpoint")
            exit(2)
        }
        let service = IDFMPrimService(endpoint: endpoint, stopResolver: { id in
            guard id == "32121" else { return nil }
            // Exact public GetStopsDetails fixture: physical 32121, Code IDFM:22105,
            // source FR::Quay:22105:FR1, monomodalStopPlace:42318, TransportMode 3.
            return IDFMStopMetadata(stopId: "32121", stopName: "Bérault", city: "Vincennes",
                                    primQuayRef: "STIF:StopPoint:Q:22105:",
                                    primStopAreaRef: "STIF:StopArea:SP:42318:", transportMode: 3)
        }, loader: { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw IDFMPrimError.invalidResponse }
            let received = Date()
            if let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let fetched = IDFMPrimParser.date(envelope["fetchedAt"]),
               let expires = IDFMPrimParser.date(envelope["expiresAt"]) {
                let mode = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "mode" }?.value ?? "unknown"
                print("Received \(mode): http=\(http.statusCode) fetchedAge=\(String(format: "%.3f", received.timeIntervalSince(fetched))) "
                      + "expiresIn=\(String(format: "%.3f", expires.timeIntervalSince(received))) "
                      + "httpAge=\(http.value(forHTTPHeaderField: "Age") ?? "absent") serverDate=\(http.value(forHTTPHeaderField: "Date") ?? "absent")")
            }
            return (data, http)
        })
        let succeeded = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                let started = Date()
                do {
                    let snapshot = try await service.lineSnapshot(routeId: "IDFM:C01742")
                    report("RER A", snapshot: snapshot, elapsed: Date().timeIntervalSince(started))
                    return true
                } catch {
                    print("RER A: failed: \(String(describing: error))")
                    return false
                }
            }
            group.addTask {
                let started = Date()
                do {
                    let snapshot = try await service.stopSnapshot(citywayStopId: "32121", routeId: "IDFM:C01371")
                    report("Bérault métro 1", snapshot: snapshot, elapsed: Date().timeIntervalSince(started))
                    return true
                } catch {
                    print("Bérault métro 1: failed: \(String(describing: error))")
                    return false
                }
            }
            var allSucceeded = true
            for await success in group { allSucceeded = allSucceeded && success }
            return allSucceeded
        }
        if !succeeded { exit(1) }
    }

    private static func report(_ label: String, snapshot: IDFMPrimSnapshot, elapsed: TimeInterval) {
        let now = Date()
        let fresh = snapshot.freshCalls(at: now)
        let sourceAges = snapshot.calls.compactMap(\.sourceRecordedAt).map { now.timeIntervalSince($0) }
        let old = sourceAges.filter { $0 > 120 }.count
        let future = sourceAges.filter { $0 < 0 }.count
        let missing = snapshot.calls.filter { $0.sourceRecordedAt == nil }.count
        let formatter = ISO8601DateFormatter()
        print("\(label): calls=\(snapshot.calls.count) fresh=\(fresh.count) empty=\(snapshot.calls.isEmpty) "
              + "staleSource=\(old) futureSource=\(future) missingSource=\(missing) "
              + "fetchedAt=\(formatter.string(from: snapshot.fetchedAt)) expiresAt=\(formatter.string(from: snapshot.expiresAt)) "
              + "seconds=\(String(format: "%.3f", elapsed))")
    }
}
