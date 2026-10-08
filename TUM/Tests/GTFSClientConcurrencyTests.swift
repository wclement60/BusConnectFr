import Foundation

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw Failure(description: message) }
}

private final class HeldState: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [HeldProtocol] = []
    private var started = 0
    private var stopped = 0
    func start(_ item: HeldProtocol) { lock.withLock { active.append(item); started += 1 } }
    func stop(_ item: HeldProtocol) {
        lock.withLock {
            // URLSession also calls stopLoading after a completed response;
            // only count cancellation while our response is still held.
            if active.contains(where: { $0 === item }) { stopped += 1 }
            active.removeAll { $0 === item }
        }
    }
    var counts: (Int, Int) { lock.withLock { (started, stopped) } }
    func release() {
        let items = lock.withLock { let all = active; active = []; return all }
        for item in items { item.complete() }
    }
}

private final class HeldProtocol: URLProtocol, @unchecked Sendable {
    static let state = HeldState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.state.start(self) }
    override func stopLoading() { Self.state.stop(self) }
    func complete() {
        guard let url = request.url else { return }
        let network = url.path.components(separatedBy: "/")[3]
        let version = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "version" }!.value!
        let body = Data(#"{"networkId":"\#(network)","version":"\#(version)","items":[],"hasMore":false}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main private enum ClientConcurrencyTests {
    static func until(line: Int = #line, _ condition: @Sendable () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Failure(description: "Timed out waiting for URLProtocol at line \(line), counts \(HeldProtocol.state.counts)")
    }
    static func cancelled<T: Sendable>(_ task: Task<T, Error>) async throws {
        do { _ = try await task.value; throw Failure(description: "Cancelled waiter returned data") }
        catch is CancellationError { }
    }
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HeldProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try GTFSPrototypeClient(baseURL: URL(string: "https://fixture.test")!, session: session)
        let state = HeldProtocol.state

        // Keep the response held while independent UI callers enter the actor.
        let tasks = (0..<20).map { _ in Task { try await client.routes(networkId: "STAR", version: "v1") } }
        try await until { state.counts.0 >= 1 }
        try await Task.sleep(for: .milliseconds(80))
        try check(state.counts.0 == 1, "Identical simultaneous pages started multiple HTTP requests")
        tasks[0].cancel()
        try await cancelled(tasks[0])
        try check(state.counts.1 == 0, "One cancelled waiter cancelled other readers")
        state.release()
        for task in tasks.dropFirst() {
            let result = try await task.value
            try check(result.networkId == "STAR" && result.version == "v1", "Shared response changed identity")
        }

        // Only concurrent work is shared: no persistent stale catalogue cache.
        let later = Task { try await client.routes(networkId: "STAR", version: "v1") }
        try await until { state.counts.0 == 2 }
        state.release()
        _ = try await later.value

        let otherNetwork = Task { try await client.routes(networkId: "OTHER", version: "v1") }
        let otherVersion = Task { try await client.routes(networkId: "STAR", version: "v2") }
        let otherPage = Task { try await client.routes(networkId: "STAR", offset: 100, version: "v1") }
        try await until { state.counts.0 == 5 }
        state.release()
        let network = try await otherNetwork.value
        let version = try await otherVersion.value
        _ = try await otherPage.value
        try check(network.networkId == "OTHER" && version.version == "v2", "Request identity crossed network/version/page")

        let first = Task { try await client.routes(networkId: "STAR", version: "cancel") }
        let second = Task { try await client.routes(networkId: "STAR", version: "cancel") }
        try await until { state.counts.0 == 6 }
        try await Task.sleep(for: .milliseconds(80))
        try check(state.counts.0 == 6, "Cancellation fixture did not share HTTP request")
        first.cancel(); second.cancel()
        try await cancelled(first); try await cancelled(second)
        try await until { state.counts.1 == 1 }

        // A new request with the same URL survives completion/cancel callbacks
        // from the old generation and retries rather than caching cancellation.
        let retry = Task { try await client.routes(networkId: "STAR", version: "cancel") }
        try await until { state.counts.0 == 7 }
        state.release()
        _ = try await retry.value
        print("GTFS transport concurrency: 20 readers -> 1 request; independent cancellation, last-reader shutdown, retry and identity isolation PASS")
    }
}
