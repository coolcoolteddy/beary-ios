// Combined with unchanged production definitions by test-song-request-contract.py.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct UIImage {
    enum Mode { case alwaysOriginal }
    let bytes: Data
    init?(data: Data) {
        guard !data.isEmpty else { return nil }
        bytes = data
    }
    func withRenderingMode(_ mode: Mode) -> UIImage { self }
}

final class Stub: URLProtocol {
    private static let lock = NSLock()
    private static var events: [String] = []
    static func record(_ event: String) {
        lock.lock()
        defer { lock.unlock() }
        events.append(event)
    }
    static var log: [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let path = url.lastPathComponent
        Self.record(path)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        if path == "hold" { return }
        let bytes: Data
        if path == "search" {
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(Set(fields.map(\.name)) == ["term", "country", "limit", "entity", "media"])
            let term = fields.first { $0.name == "term" }?.value
            if term == "Hold query" { return }
            precondition(term == "Synthetic & Co")
            bytes = Data(#"{"results":[{"trackId":5,"trackName":"Fixture","artworkUrl100":"https://fixture.invalid/result"}]}"#.utf8)
        } else {
            precondition(url.host == "fixture.invalid")
            bytes = Data(path.utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: path == "error" ? 503 : 200,
                                       httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: bytes)
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        let url = request.url!
        if url.lastPathComponent == "hold" || url.query?.contains("Hold%20query") == true {
            Self.record("cancel-" + url.lastPathComponent)
        }
    }
}

@main @MainActor
struct SongRequestTests {
    static func waitUntil(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        fatalError("Timed out, intercepted \(Stub.log)")
    }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let cache = URLCache(memoryCapacity: 500_000, diskCapacity: 0, diskPath: nil)
        config.urlCache = cache
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let art = BearySongArtwork(session: session)
        let base = "https://fixture.invalid/"
        let local = URL(string: base + "cache")!
        cache.storeCachedResponse(CachedURLResponse(response: HTTPURLResponse(url: local, statusCode: 200,
            httpVersion: nil, headerFields: nil)!, data: Data("local".utf8)), for: URLRequest(url: local))
        var displayed = [String]()
        func show(_ image: UIImage) { displayed.append(String(decoding: image.bytes, as: UTF8.self)) }
        for _ in 0..<25 {
            precondition(art.cached(base + "miss") == nil)
            precondition(art.cached(local.absoluteString)?.bytes == Data("local".utf8))
        }
        art.loadOnTap(local.absoluteString, isCurrent: { true }, apply: show)
        art.loadOnTap(base + "denied", isCurrent: { false }, apply: show)
        art.loadOnTap("file:///fixture", isCurrent: { true }, apply: show)
        art.loadOnTap(base + "beforeExit", isCurrent: { true }, apply: show)
        art.cancel()
        do {
            _ = try await searchCatalog(term: "Synthetic & Co", session: session, isCurrent: { false })
            fatalError("revoked search admitted")
        } catch is CancellationError {}
        precondition(Stub.log.isEmpty && displayed == ["local"])

        let songs = try await searchCatalog(term: "Synthetic & Co", session: session, isCurrent: { true })
        precondition(songs.first?.artworkURL == base + "result" && Stub.log == ["search"])
        art.loadOnTap(base + "hold", isCurrent: { true }, apply: show)
        art.loadOnTap(base + "hold", isCurrent: { true }, apply: show)
        try await waitUntil { Stub.log.contains("hold") }
        art.cancel()
        try await waitUntil { Stub.log.contains("cancel-hold") }
        precondition(Stub.log.filter { $0 == "hold" }.count == 1)

        var checks = 0
        art.loadOnTap(base + "stale", isCurrent: { checks += 1; return checks < 3 }, apply: show)
        try await waitUntil { checks == 3 }
        art.loadOnTap(base + "error", isCurrent: { checks += 1; return true }, apply: show)
        try await waitUntil { checks == 6 }
        art.loadOnTap(base + "new", isCurrent: { true }, apply: show)
        try await waitUntil { displayed.last == "new" }
        precondition(displayed == ["local", "new"])
        precondition(Stub.log == ["search", "hold", "cancel-hold", "stale", "error", "new"])

        let search = Task {
            try await searchCatalog(term: "Hold query", session: session, isCurrent: { true })
        }
        try await waitUntil { Stub.log.last == "search" }
        search.cancel()
        do {
            _ = try await search.value
            fatalError("Cancelled query returned")
        } catch { precondition(BearySongCatalogLogic.isCancellation(error)) }
        try await waitUntil { Stub.log.last == "cancel-search" }
        precondition(Stub.log.filter { $0 == "search" }.count == 2)

        var state = BearySongPlaybackState()
        let old = state.begin(songID: "same")
        let new = state.begin(songID: "same")
        precondition(!state.finish(old) && state.active == new && state.finish(new))
        try await testRoutes(session: session, result: songs[0])
        print("PASS local-only binding, explicit search/tap, cancellation, deduplication, stale owner, failure, replacement and playback identity")
    }
}
