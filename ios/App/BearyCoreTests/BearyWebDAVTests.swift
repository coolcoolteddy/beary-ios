import CryptoKit
import XCTest

// ===== WebDAV 同步测试 =====
//
// 全走 URLProtocol stub（内存网盘），不碰真账号、不碰真网盘。
// 密码走内存 store（假值 "testpass"）注入 sync——CI 测试宿主无签名、
// 真钥匙串拒写（LAN 测试同款实证），传输测试依赖它会全报 unauthorized。UserDefaults 的三项配置键同样 setUp 写、tearDown 删。
// 下载任务（downloadTask）stub 接不住——URLProtocol 区分不了 data／
// download 任务，client.download 与返页前媒体预热不在本支 stub 覆盖
// 内，等 Li 真机联调时验（见 SUMMARY.md）。

// MARK: - 内存网盘 stub

/// path -> 文件（只认 /dav 前缀下的路径，如 /Beary/entries/x.json）。
final class BearyWebDAVStubURLProtocol: URLProtocol {

    struct StubFile {
        var data: Data
        var etag: String
        var lastModified: Date
    }

    static var files: [String: StubFile] = [:]
    /// 已建目录（带尾斜杠；MKCOL 建、MOVE 改名，PROPFIND 不存在的目录回 404）。
    static var dirs: Set<String> = ["/"]
    /// "METHOD /Beary/..." -> 调用次数。
    static var counts: [String: Int] = [:]
    /// 期望的 Authorization 头（nil 即不校验）。
    static var expectedAuth: String?
    /// MKCOL 固定回的状态（nil 即 201）。
    static var mkcolStatus: Int?
    /// 上次请求收到的 Authorization 头（断言 Basic 用）。
    static var lastAuthHeader: String?

    static func reset() {
        files = [:]
        dirs = ["/"]
        counts = [:]
        expectedAuth = "Basic " + Data("testuser:testpass".utf8).base64EncodedString()
        mkcolStatus = nil
        lastAuthHeader = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "dav.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    /// 去掉 /dav 前缀，得网盘内路径（"" 即根）。
    private static func stubPath(for url: URL) -> String {
        let path = url.path
        guard path.hasPrefix("/dav") else { return path }
        return String(path.dropFirst("/dav".count))
    }

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            out.append(buffer, count: read)
        }
        return out
    }

    /// 一份清单共用一个 formatter（逐条新建在 700 条清单上是
    /// 秒级开销，见 BearyWebDAVMultistatusParser 同款注记）。
    private static func rfc1123Formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    private func respond(status: Int, headers: [String: String] = [:], body: Data? = nil) {
        guard let client, let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client.urlProtocol(self, didLoad: body) }
        client.urlProtocolDidFinishLoading(self)
    }

    private func multistatusXML(path: String, children: [(href: String, etag: String?, lastModified: Date?, isCollection: Bool)]) -> Data {
        let formatter = Self.rfc1123Formatter()
        var xml = """
            <?xml version="1.0" encoding="utf-8" ?>
            <D:multistatus xmlns:D="DAV:">
            """
        for child in children {
            xml += """
                <D:response>
                  <D:href>\(child.href)</D:href>
                  <D:propstat>
                    <D:prop>
                      <D:getetag>\(child.etag.map { "\"\($0)\"" } ?? "")</D:getetag>
                      <D:getlastmodified>\(child.lastModified.map { formatter.string(from: $0) } ?? "")</D:getlastmodified>
                      <D:resourcetype>\(child.isCollection ? "<D:collection/>" : "")</D:resourcetype>
                    </D:prop>
                    <D:status>HTTP/1.1 200 OK</D:status>
                  </D:propstat>
                </D:response>
                """
        }
        xml += "</D:multistatus>"
        return Data(xml.utf8)
    }

    override func startLoading() {
        guard let client, let url = request.url, let method = request.httpMethod else { return }
        let path = Self.stubPath(for: url)
        Self.counts["\(method) \(path)", default: 0] += 1
        Self.lastAuthHeader = request.value(forHTTPHeaderField: "Authorization")
        if let expected = Self.expectedAuth, Self.lastAuthHeader != expected {
            respond(status: 401)
            return
        }
        switch method {
        case "PROPFIND":
            handlePropfind(path: path)
        case "GET":
            if let file = Self.files[path] {
                respond(status: 200, headers: ["ETag": "\"\(file.etag)\""], body: file.data)
            } else {
                respond(status: 404)
            }
        case "PUT":
            let data = Self.readBody(request)
            let count = Self.counts["PUT \(path)", default: 0]
            let etag = "v\(count)"
            Self.files[path] = StubFile(data: data, etag: etag, lastModified: Date())
            respond(status: 201, headers: ["ETag": "\"\(etag)\""])
        case "DELETE":
            let dir = path.hasSuffix("/") ? path : path + "/"
            if Self.files.removeValue(forKey: path) != nil || Self.dirs.remove(dir) != nil {
                respond(status: 204)
            } else {
                respond(status: 404)
            }
        case "MKCOL":
            let dir = path.hasSuffix("/") ? path : path + "/"
            if let status = Self.mkcolStatus {
                if status == 201 { Self.dirs.insert(dir) }
                respond(status: status)
            } else if Self.dirs.contains(dir) {
                respond(status: 405)
            } else {
                Self.dirs.insert(dir)
                respond(status: 201)
            }
        case "MOVE":
            // Destination 是绝对 URL；目标已存在（Overwrite: F）回 412。
            guard let destination = request.value(forHTTPHeaderField: "Destination"),
                  let destURL = URL(string: destination) else {
                respond(status: 400)
                return
            }
            let dest = Self.stubPath(for: destURL)
            let moving = Self.files.keys.filter { $0 == path || $0.hasPrefix(path + "/") }
            let movingDirs = Self.dirs.filter { $0 == path + "/" || $0.hasPrefix(path + "/") }
            let destExists = Self.files.keys.contains { $0 == dest || $0.hasPrefix(dest + "/") }
                || Self.dirs.contains(dest + "/")
            if moving.isEmpty && movingDirs.isEmpty {
                respond(status: 404)
            } else if destExists {
                respond(status: 412)
            } else {
                for key in moving {
                    Self.files[dest + String(key.dropFirst(path.count))] = Self.files.removeValue(forKey: key)
                }
                for dir in movingDirs {
                    Self.dirs.remove(dir)
                    Self.dirs.insert(dest + String(dir.dropFirst(path.count)))
                }
                respond(status: 201)
            }
        default:
            respond(status: 405)
        }
    }

    private func handlePropfind(path: String) {
        // 单文件：只回它自己。
        if let file = Self.files[path] {
            respond(status: 207, body: multistatusXML(path: path, children: [
                (href: "/dav\(path)", etag: file.etag, lastModified: file.lastModified, isCollection: false),
            ]))
            return
        }
        // 不存在的非目录路径：真实 WebDAV 回 404（不能当空目录回 207，
        // 否则媒体上传会误判文件已在云端、跳过 PUT）。
        let dir = path.isEmpty ? "/" : (path.hasSuffix("/") ? path : path + "/")
        let hasChildren = Self.files.keys.contains { $0.hasPrefix(dir) }
        if !Self.dirs.contains(dir) && !hasChildren {
            respond(status: 404)
            return
        }
        // 目录：回自己＋直属子文件＋直属子目录。
        var children: [(href: String, etag: String?, lastModified: Date?, isCollection: Bool)] = [
            (href: "/dav\(path.isEmpty ? "/" : path)", etag: nil, lastModified: nil, isCollection: true),
        ]
        var subdirs = Set<String>()
        for (filePath, file) in Self.files {
            guard filePath.hasPrefix(dir) else { continue }
            let rest = String(filePath.dropFirst(dir.count))
            if let slash = rest.firstIndex(of: "/") {
                subdirs.insert(String(rest[..<slash]))
            } else if !rest.isEmpty {
                children.append((href: "/dav\(filePath)", etag: file.etag, lastModified: file.lastModified, isCollection: false))
            }
        }
        // 已建的直属子目录（MKCOL 建的，没文件也存在）。
        for known in Self.dirs where known != dir && known.hasPrefix(dir) {
            let rest = String(known.dropFirst(dir.count)).dropLast()
            if !rest.isEmpty && !rest.contains("/") {
                subdirs.insert(String(rest))
            }
        }
        for sub in subdirs.sorted() {
            children.append((href: "/dav\(dir)\(sub)", etag: nil, lastModified: nil, isCollection: true))
        }
        respond(status: 207, body: multistatusXML(path: path, children: children))
    }

    override func stopLoading() {}
}

// MARK: - 测试

final class BearyWebDAVTests: XCTestCase {

    private let accountId = 999001
    private var sync: BearyWebDAVSync!
    private var client: BearyWebDAVClient!

    override func setUp() {
        super.setUp()
        BearyWebDAVStubURLProtocol.reset()
        let defaults = UserDefaults.standard
        defaults.set("jianguoyun", forKey: "beary.webdav.provider")
        defaults.set("https://dav.test/dav", forKey: "beary.webdav.address")
        defaults.set("testuser", forKey: "beary.webdav.account")
        let passwordStore = BearyWebDAVInMemoryPasswordStore()
        XCTAssertTrue(passwordStore.save("testpass"))
        BearyWebDAVEnabled.setEnabled(true)
        BearySyncDecodeQuarantine.purge(accountId: accountId)
        BearySyncTestHelpers.purgeSyncStores(accountId: accountId)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BearyWebDAVStubURLProtocol.self]
        let stubSession = URLSession(configuration: config)
        sync = BearyWebDAVSync(accountId: accountId)
        sync.testSession = stubSession
        sync.testPasswordStore = passwordStore
        client = BearyWebDAVClient(
            baseURL: URL(string: "https://dav.test/dav")!,
            username: "testuser", password: "testpass", session: stubSession
        )
    }

    override func tearDown() {
        BearyWebDAVStubURLProtocol.reset()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "beary.webdav.provider")
        defaults.removeObject(forKey: "beary.webdav.address")
        defaults.removeObject(forKey: "beary.webdav.account")
        BearyWebDAVEnabled.setEnabled(false)
        UserDefaults.standard.removeObject(forKey: BearyWebDAVSync.propfindWarningKeyPrefix + String(accountId))
        BearySyncDecodeQuarantine.purge(accountId: accountId)
        BearySyncTestHelpers.purgeSyncStores(accountId: accountId)
        super.tearDown()
    }

    // MARK: - 小件

    private func awaitResult<T>(
        _ call: (@escaping (Result<T, APIError>) -> Void) -> Void
    ) -> Result<T, APIError> {
        let exp = expectation(description: "webdav")
        var out: Result<T, APIError>?
        var timedOut = false
        let lock = NSLock()
        call { result in
            lock.lock()
            let late = timedOut
            if !late { out = result }
            lock.unlock()
            // 超时后迟到的回调不再 fulfill 已等完的 expectation。
            if !late { exp.fulfill() }
        }
        // 30 秒与 LAN 同步测试同口径：5 秒在 CI 负载下太紧
        // （2026-12-15 main CI 两测首轮 fetch 5 秒超时实证，
        // 同 tree 批尾 PR CI 全绿；根因未证实，超时信息带
        // stub 请求计数，下次红能分清卡在哪一步）。
        waitForExpectations(timeout: 30)
        lock.lock()
        timedOut = out == nil
        let result = out
        lock.unlock()
        guard let result else {
            XCTFail("webdav call did not complete within 30s; stub requests: \(BearyWebDAVStubURLProtocol.counts)")
            return .failure(.network(URLError(.timedOut)))
        }
        return result
    }

    private func publishEntry(clientReq: String, content: String) -> Result<BearyPublishResult, APIError> {
        awaitResult { completion in
            sync.publishEntry(
                content: content, images: [], weather: nil, quoteId: nil,
                published: nil, mentionedUserId: nil, title: nil, clientReq: clientReq,
                locationName: nil, locationDistrict: nil,
                locationLatitude: nil, locationLongitude: nil,
                locationCountry: nil, locationRegion: nil, locationCity: nil,
                locationStreet: nil, temperature: nil,
                liveVideos: nil, imgDims: nil, visibility: nil, tags: nil,
                date: nil, timeZoneName: nil, video: nil, publishQuote: false,
                uploadProgress: nil, completion: completion
            )
        }
    }

    private func fetchEntries() -> Result<EntryList, APIError> {
        awaitResult { completion in
            sync.fetchEntries(
                scope: .timeline, limit: 50, before: nil, beforeId: nil,
                since: nil, sinceId: nil, vis: nil, forceRefresh: false,
                completion: completion
            )
        }
    }

    private func fetchTrash() -> Result<TrashPage, APIError> {
        awaitResult { completion in
            sync.fetchTrash(before: nil, beforeId: nil, completion: completion)
        }
    }

    /// 把已拉到的篇播种进本机 store（day 文件＋完整性标记），
    /// 让下一轮 pull 能走“本机副本”分支。
    private func seedLocalStore(with entry: Entry) {
        guard let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else {
            XCTFail("seedLocalStore: no dayKey")
            return
        }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: [entry]))
        XCTAssertTrue(BearyEntrySyncStore.writeCompletion(accountId: accountId, entryCount: 1))
    }

    // MARK: - 客户端

    func testParseMultistatus() {
        let xml = """
            <?xml version="1.0" encoding="utf-8" ?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>/dav/Beary/entries/</D:href>
                <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
              </D:response>
              <D:response>
                <D:href>/dav/Beary/entries/dav-abc%201.json</D:href>
                <D:propstat><D:prop>
                  <D:getetag>W/"v3"</D:getetag>
                  <D:getlastmodified>Wed, 09 Dec 2026 12:00:00 GMT</D:getlastmodified>
                  <D:resourcetype/>
                </D:prop></D:propstat>
              </D:response>
            </D:multistatus>
            """
        let resources = BearyWebDAVClient.parseMultistatus(Data(xml.utf8))
        XCTAssertEqual(resources.count, 2)
        XCTAssertTrue(resources[0].isCollection)
        XCTAssertEqual(resources[0].href, "/dav/Beary/entries/")
        XCTAssertFalse(resources[1].isCollection)
        XCTAssertEqual(resources[1].href, "/dav/Beary/entries/dav-abc 1.json")
        XCTAssertEqual(resources[1].etag, "v3")
        XCTAssertNotNil(resources[1].lastModified)
    }

    func testBasicAuthHeaderSent() {
        _ = awaitResult { completion in
            client.propfind(path: "/Beary", completion: completion)
        }
        XCTAssertEqual(
            BearyWebDAVStubURLProtocol.lastAuthHeader,
            "Basic " + Data("testuser:testpass".utf8).base64EncodedString()
        )
    }

    func testUnauthorizedMapsToAuthFailed() {
        BearyWebDAVStubURLProtocol.expectedAuth = "Basic " + Data("testuser:wrong".utf8).base64EncodedString()
        let result = awaitResult { completion in
            client.propfind(path: "/Beary", completion: completion)
        }
        guard case .failure(let error) = result else {
            return XCTFail("expected failure, got \(result)")
        }
        if case .unauthorized = error { return }
        XCTFail("expected .unauthorized, got \(error)")
    }

    func testMkcol405IsSuccess() {
        BearyWebDAVStubURLProtocol.mkcolStatus = 405
        let result = awaitResult { completion in
            client.mkcol(path: "/Beary", completion: completion)
        }
        guard case .success = result else {
            return XCTFail("MKCOL 405 should succeed, got \(result)")
        }
    }

    func testDeleteMissingFileIsSuccess() {
        let result = awaitResult { completion in
            client.delete(path: "/Beary/entries/no-such.json", completion: completion)
        }
        guard case .success = result else {
            return XCTFail("DELETE 404 should succeed, got \(result)")
        }
    }

    // MARK: - 传输往返

    func testPublishThenFetch() {
        let published = publishEntry(clientReq: "req-1", content: "hello webdav")
        guard case .success(let result) = published, let id = result.id else {
            return XCTFail("publish failed: \(published)")
        }
        XCTAssertEqual(id, BearyWebDAVIdMap.davId(forClientReq: "req-1"))
        XCTAssertEqual(result.deduped, false)

        let fetched = fetchEntries()
        guard case .success(let list) = fetched else {
            return XCTFail("fetch failed: \(fetched)")
        }
        XCTAssertEqual(list.entries?.count, 1)
        XCTAssertEqual(list.entries?.first?.id, id)
        XCTAssertEqual(list.entries?.first?.content, "hello webdav")

        // 同一 clientReq 再发一次：去重，不上两份。
        let republished = publishEntry(clientReq: "req-1", content: "hello webdav")
        guard case .success(let second) = republished else {
            return XCTFail("republish failed: \(republished)")
        }
        XCTAssertEqual(second.deduped, true)
        XCTAssertEqual(second.id, id)
    }

    /// 旧版小写 /beary/ 里已有数据：首轮同步整目录迁移到 /Beary/，
    /// 日记照常拉到，旧路径不再留文件。
    func testLegacyLowercaseRootMigrates() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let legacy = BearySyncTestHelpers.makeEntry(id: "legacy-1", createdAtMs: now, content: "legacy diary")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        BearyWebDAVStubURLProtocol.files["/beary/entries/legacy-1.json"] =
            .init(data: try! encoder.encode(legacy), etag: "l1", lastModified: Date())

        let fetched = fetchEntries()
        guard case .success(let list) = fetched else {
            return XCTFail("fetch failed: \(fetched)")
        }
        XCTAssertEqual(list.entries?.first?.id, "legacy-1")
        XCTAssertEqual(list.entries?.first?.content, "legacy diary")
        XCTAssertNotNil(BearyWebDAVStubURLProtocol.files["/Beary/entries/legacy-1.json"])
        XCTAssertNil(BearyWebDAVStubURLProtocol.files["/beary/entries/legacy-1.json"])
        XCTAssertEqual(BearyWebDAVStubURLProtocol.counts["MOVE /beary"] ?? 0, 1)
    }

    /// 新旧两目录并存且旧目录还有数据：整轮失败停下，不静默
    /// 只读新目录把旧数据搁置。
    func testLegacyAndNewRootCoexistWithDataFails() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let legacy = BearySyncTestHelpers.makeEntry(id: "legacy-1", createdAtMs: now, content: "legacy diary")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        BearyWebDAVStubURLProtocol.files["/beary/entries/legacy-1.json"] =
            .init(data: try! encoder.encode(legacy), etag: "l1", lastModified: Date())
        BearyWebDAVStubURLProtocol.dirs.insert("/Beary/")
        BearyWebDAVStubURLProtocol.dirs.insert("/Beary/entries/")

        guard case .failure = fetchEntries() else {
            return XCTFail("coexisting roots with legacy data should fail")
        }
        XCTAssertNotNil(BearyWebDAVStubURLProtocol.files["/beary/entries/legacy-1.json"])
    }

    func testEtagSkipsRefetch() {
        let published = publishEntry(clientReq: "req-1", content: "hello webdav")
        guard case .success(let result) = published, result.id != nil else {
            return XCTFail("publish failed: \(published)")
        }
        // GET 计数按基线相对断言：发布流程本身可能已 GET 过正文，
        // 不假设首拉前计数为 0。
        let entryPath = BearyWebDAVStubURLProtocol.files.keys.first { $0.hasSuffix("/\(result.id!).json") } ?? ""
        XCTAssertTrue(entryPath.hasPrefix("/Beary/entries/"), "published file should live under entries: \(entryPath)")
        let getBaseline = BearyWebDAVStubURLProtocol.counts["GET \(entryPath)"] ?? 0
        let first = fetchEntries()
        guard case .success(let list) = first, let entry = list.entries?.first else {
            return XCTFail("first fetch failed: \(first)")
        }
        XCTAssertEqual(BearyWebDAVStubURLProtocol.counts["GET \(entryPath)"] ?? 0, getBaseline + 1)

        seedLocalStore(with: entry)

        let second = fetchEntries()
        guard case .success(let list2) = second else {
            return XCTFail("second fetch failed: \(second)")
        }
        XCTAssertEqual(list2.entries?.count, 1)
        XCTAssertEqual(list2.entries?.first?.id, entry.id)
        // etag 没变：第二轮不再 GET 正文。
        XCTAssertEqual(BearyWebDAVStubURLProtocol.counts["GET \(entryPath)"] ?? 0, getBaseline + 1)
    }

    func testDeleteMovesEntryToTrash() {
        let published = publishEntry(clientReq: "req-1", content: "to delete")
        guard case .success(let result) = published, let id = result.id else {
            return XCTFail("publish failed: \(published)")
        }
        let deleted = awaitResult { completion in
            sync.deleteEntry(id: id, completion: completion)
        }
        guard case .success = deleted else {
            return XCTFail("delete failed: \(deleted)")
        }
        let entries = fetchEntries()
        guard case .success(let list) = entries else {
            return XCTFail("fetch failed: \(entries)")
        }
        XCTAssertEqual(list.entries?.count, 0)
        let trash = fetchTrash()
        guard case .success(let page) = trash else {
            return XCTFail("fetchTrash failed: \(trash)")
        }
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items.first?.id, id)
    }

    func testRestoreDeletesRemoteTrash() {
        let published = publishEntry(clientReq: "req-1", content: "to restore")
        guard case .success(let result) = published, let id = result.id else {
            return XCTFail("publish failed: \(published)")
        }
        _ = awaitResult { completion in sync.deleteEntry(id: id, completion: completion) }
        let trashBefore = fetchTrash()
        guard case .success(let page) = trashBefore, page.items.count == 1 else {
            return XCTFail("trash should have 1 item: \(trashBefore)")
        }
        // 本机恢复：日记 store 里有这篇，回收站 store 里没有。
        let entry = BearySyncTestHelpers.makeEntry(id: id, createdAtMs: Int(Date().timeIntervalSince1970 * 1000))
        seedLocalStore(with: entry)
        BearyTrashSyncStore.purgeAccount(accountId: accountId)

        let trashAfter = fetchTrash()
        guard case .success(let pageAfter) = trashAfter else {
            return XCTFail("fetchTrash failed: \(trashAfter)")
        }
        XCTAssertEqual(pageAfter.items.count, 0)
        XCTAssertFalse(BearyWebDAVStubURLProtocol.files.keys.contains { $0.hasPrefix("/Beary/trash/") && $0.hasSuffix("/\(id).json") })
    }

    // MARK: - 媒体

    func testMediaUploadKeyIsBareSha() {
        let data = Data("fake-image-bytes".utf8)
        let expectedKey = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(expectedKey.count, 64)
        let uploaded = awaitResult { completion in
            sync.uploadMedia(
                data: data, mimeType: "image/jpeg", width: 100, height: 100,
                thumbData: nil, liveVideoData: nil, fingerprint: nil,
                progress: nil, completion: completion
            )
        }
        guard case .success(let result) = uploaded else {
            return XCTFail("uploadMedia failed: \(uploaded)")
        }
        XCTAssertEqual(result.key, expectedKey)
        XCTAssertNotNil(BearyWebDAVStubURLProtocol.files["/Beary/media/\(expectedKey)"])
        // 再传一次同一份：PROPFIND 见已在云端，不重传。
        let putCountBefore = BearyWebDAVStubURLProtocol.counts["PUT /Beary/media/\(expectedKey)"] ?? 0
        _ = awaitResult { completion in
            sync.uploadMedia(
                data: data, mimeType: "image/jpeg", width: 100, height: 100,
                thumbData: nil, liveVideoData: nil, fingerprint: nil,
                progress: nil, completion: completion
            )
        }
        XCTAssertEqual(BearyWebDAVStubURLProtocol.counts["PUT /Beary/media/\(expectedKey)"] ?? 0, putCountBefore)
    }

    // MARK: - id 映射

    func testDavIdDeterministicAndNotePublished() {
        let first = BearyWebDAVIdMap.davId(forClientReq: "req-1")
        let second = BearyWebDAVIdMap.davId(forClientReq: "req-1")
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.hasPrefix("dav-"))
        XCTAssertNotEqual(first, BearyWebDAVIdMap.davId(forClientReq: "req-2"))
        XCTAssertNil(BearyWebDAVIdMap.clientReq(forDavId: first, accountId: accountId))
        BearyWebDAVIdMap.notePublished(accountId: accountId, davId: first, clientReq: "req-1")
        XCTAssertEqual(BearyWebDAVIdMap.clientReq(forDavId: first, accountId: accountId), "req-1")
        BearyWebDAVIdMap.noteCloudId(accountId: accountId, davId: first, cloudId: "cloud-9")
        let entry = BearySyncTestHelpers.makeEntry(id: first, createdAtMs: 1)
        XCTAssertEqual(BearyWebDAVIdMap.resolvedEntry(entry, accountId: accountId).id, "cloud-9")
    }


    // MARK: - 解码失败毒丸保活

    /// 远端一篇坏 JSON：前 3 轮整轮失败（不进收尾、本机两篇都在、
    /// 坏文件不动），第 4 轮隔离——好篇照常返回、坏篇以本机副本
    /// 保留返回，坏文件仍不删不覆盖。
    func testCorruptRemoteEntryFailsThenQuarantinesPreservingLocal() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let good = BearySyncTestHelpers.makeEntry(id: "good-1", createdAtMs: now, content: "good remote")
        let badLocal = BearySyncTestHelpers.makeEntry(id: "bad-1", createdAtMs: now - 1000, content: "local bad copy")
        guard let dayKey = BearyBeijingDay.dayKey(ofMs: now, tzName: good.tzName) else {
            return XCTFail("no dayKey")
        }
        XCTAssertTrue(BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey,
                                                  entries: [good, badLocal]))
        XCTAssertTrue(BearyEntrySyncStore.writeCompletion(accountId: accountId, entryCount: 2))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        BearyWebDAVStubURLProtocol.files["/Beary/entries/good-1.json"] =
            .init(data: try! encoder.encode(good), etag: "g1", lastModified: Date())
        BearyWebDAVStubURLProtocol.files["/Beary/entries/bad-1.json"] =
            .init(data: Data("not json".utf8), etag: "bad1", lastModified: Date())

        for round in 1...3 {
            guard case .failure = fetchEntries() else {
                return XCTFail("round \(round) should fail whole round")
            }
            let localIds = Set((BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? [])
                .compactMap { $0.id })
            XCTAssertEqual(localIds, ["good-1", "bad-1"], "round \(round) must not finalize-delete local")
            XCTAssertEqual(BearyWebDAVStubURLProtocol.files["/Beary/entries/bad-1.json"]?.data,
                           Data("not json".utf8))
        }

        guard case .success(let list) = fetchEntries() else {
            return XCTFail("4th round should quarantine and succeed")
        }
        let byId = Dictionary(uniqueKeysWithValues: (list.entries ?? []).map { ($0.id ?? "", $0) })
        XCTAssertEqual(byId["good-1"]?.content, "good remote")
        XCTAssertEqual(byId["bad-1"]?.content, "local bad copy")
        XCTAssertEqual(BearyWebDAVStubURLProtocol.files["/Beary/entries/bad-1.json"]?.data,
                       Data("not json".utf8))

        // 远端修好（新 etag＋合法 JSON）即自动解除隔离、返回新版。
        let fixed = BearySyncTestHelpers.makeEntry(id: "bad-1", createdAtMs: now - 1000, content: "fixed remote")
        BearyWebDAVStubURLProtocol.files["/Beary/entries/bad-1.json"] =
            .init(data: try! encoder.encode(fixed), etag: "bad2", lastModified: Date())
        guard case .success(let healed) = fetchEntries() else {
            return XCTFail("healed fetch should succeed")
        }
        XCTAssertEqual(healed.entries?.first(where: { $0.id == "bad-1" })?.content, "fixed remote")
    }

    /// 回收站腿同款：坏 trash 文件前 3 轮整轮失败、本机回收站不动，
    /// 第 4 轮隔离保留本机条目、好条目照常返回。
    func testCorruptRemoteTrashFailsThenQuarantinesPreservingLocal() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let good = BearySyncTestHelpers.makeTrashItem(id: "trash-good", deletedAtMs: now)
        let badLocal = BearySyncTestHelpers.makeTrashItem(id: "trash-bad", deletedAtMs: now - 1000)
        XCTAssertTrue(BearyTrashSyncStore.saveAll(accountId: accountId, items: [good, badLocal]))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        BearyWebDAVStubURLProtocol.files["/Beary/trash/trash-good.json"] =
            .init(data: try! encoder.encode(good), etag: "tg1", lastModified: Date())
        BearyWebDAVStubURLProtocol.files["/Beary/trash/trash-bad.json"] =
            .init(data: Data("{broken".utf8), etag: "tb1", lastModified: Date())

        for round in 1...3 {
            guard case .failure = fetchTrash() else {
                return XCTFail("round \(round) should fail whole round")
            }
            let localIds = Set((BearyTrashSyncStore.loadAll(accountId: accountId) ?? []).map { $0.id })
            XCTAssertEqual(localIds, ["trash-good", "trash-bad"])
            XCTAssertEqual(BearyWebDAVStubURLProtocol.files["/Beary/trash/trash-bad.json"]?.data,
                           Data("{broken".utf8))
        }

        guard case .success(let page) = fetchTrash() else {
            return XCTFail("4th round should quarantine and succeed")
        }
        XCTAssertEqual(Set(page.items.map { $0.id }), ["trash-good", "trash-bad"])
        XCTAssertEqual(BearyWebDAVStubURLProtocol.files["/Beary/trash/trash-bad.json"]?.data,
                       Data("{broken".utf8))
    }

    // MARK: - 原始计数／700 预警／年月分片（本地化批4支15）

    /// 新发布进年月分片目录，不再写旧扁平路径。
    func testPublishWritesYearMonthShard() {
        let published = publishEntry(clientReq: "req-shard", content: "sharded")
        guard case .success(let result) = published, let id = result.id else {
            return XCTFail("publish failed: \(published)")
        }
        let paths = BearyWebDAVStubURLProtocol.files.keys.filter { $0.hasSuffix("/\(id).json") }
        XCTAssertEqual(paths.count, 1)
        let path = paths.first ?? ""
        let parts = path.split(separator: "/").map(String.init)
        XCTAssertEqual(parts.count, 4, "expected /beary/entries/yyyy-MM/id.json, got \(path)")
        XCTAssertTrue(BearyWebDAVSync.isShardName(parts[2]), "shard name: \(path)")
        XCTAssertNil(BearyWebDAVStubURLProtocol.files["/beary/entries/\(id).json"])
    }

    /// 旧扁平文件照常读、删时搬进 trash 分片且扁平份删除。
    func testLegacyFlatEntryReadableAndDeletable() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let entry = BearySyncTestHelpers.makeEntry(id: "legacy-1", createdAtMs: now, content: "legacy flat")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        BearyWebDAVStubURLProtocol.files["/beary/entries/legacy-1.json"] =
            .init(data: try! encoder.encode(entry), etag: "l1", lastModified: Date())
        guard case .success(let list) = fetchEntries() else {
            return XCTFail("legacy flat fetch failed")
        }
        XCTAssertEqual(list.entries?.first?.content, "legacy flat")
        guard case .success = awaitResult({ completion in
            sync.deleteEntry(id: "legacy-1", completion: completion)
        }) else {
            return XCTFail("legacy flat delete failed")
        }
        XCTAssertNil(BearyWebDAVStubURLProtocol.files["/beary/entries/legacy-1.json"])
        let trashPaths = BearyWebDAVStubURLProtocol.files.keys
            .filter { $0.hasPrefix("/Beary/trash/") && $0.hasSuffix("/legacy-1.json") }
        XCTAssertEqual(trashPaths.count, 1)
        XCTAssertEqual(trashPaths.first?.split(separator: "/").count, 4)
    }

    /// 750 按原始资源数判：749 个非 json＋目录自身＝750，整轮失败，
    /// 不因 json 数为 0 就当清单完整。junk 直接放 /Beary 下，
    /// 不走旧目录迁移（那会先 MOVE 近 700 个文件，徒增耗时）。
    func testPropfindCapCountsRawResourcesIncludingNonJSON() {
        for i in 0..<749 {
            BearyWebDAVStubURLProtocol.files["/Beary/entries/junk-\(i).txt"] =
                .init(data: Data("x".utf8), etag: "j\(i)", lastModified: Date())
        }
        guard case .failure = fetchEntries() else {
            return XCTFail("raw count 750 should fail the round")
        }
    }

    /// 700 原始数预警：本轮照常成功，标记落 UserDefaults。
    func testPropfindWarnThresholdRecordsWarning() {
        for i in 0..<699 {
            BearyWebDAVStubURLProtocol.files["/Beary/entries/junk-\(i).txt"] =
                .init(data: Data("x".utf8), etag: "j\(i)", lastModified: Date())
        }
        guard case .success = fetchEntries() else {
            return XCTFail("raw count 700 should warn but succeed")
        }
        let warning = UserDefaults.standard.string(
            forKey: BearyWebDAVSync.propfindWarningKeyPrefix + String(accountId))
        XCTAssertNotNil(warning)
        XCTAssertTrue(warning?.contains("700") == true, "warning: \(warning ?? "nil")")
    }

    func testShardNameAndValidation() {
        // 2026-12-14T00:00:00Z
        XCTAssertEqual(BearyWebDAVSync.shardName(forMs: 1797206400000), "2026-12")
        XCTAssertTrue(BearyWebDAVSync.isShardName("2026-01"))
        XCTAssertFalse(BearyWebDAVSync.isShardName("2026-13"))
        XCTAssertFalse(BearyWebDAVSync.isShardName("2026-1"))
        XCTAssertFalse(BearyWebDAVSync.isShardName("entries"))
        XCTAssertTrue(BearyWebDAVSync.propfindCapped(rawCount: 750))
        XCTAssertFalse(BearyWebDAVSync.propfindCapped(rawCount: 749))
    }

    // MARK: - 选路

    func testSelectTransportKindPrefersWebDAV() {
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(
                iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: true,
                webdavAvailable: true
            ),
            .webdav
        )
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(
                iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: true,
                webdavAvailable: false
            ),
            .iCloud
        )
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(
                iCloudAvailable: false, lanAvailable: false, firstSyncConfirmed: false,
                webdavAvailable: false
            ),
            .local
        )
    }
}
