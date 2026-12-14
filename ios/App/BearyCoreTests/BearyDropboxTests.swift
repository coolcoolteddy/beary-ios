import XCTest

// ===== Dropbox 同步测试 =====
//
// 全走 URLProtocol stub（内存 Dropbox），不碰真账号。access token
// 走 fixedAccessToken 注入，refresh token 走内存 store。

final class BearyDropboxStubURLProtocol: URLProtocol {
    /// path -> (data, rev)
    static var files: [String: (Data, String)] = [:]
    static var folders: Set<String> = [""]
    private static var revCounter = 0

    static func reset() {
        files = [:]
        folders = [""]
        revCounter = 0
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.dropboxapi.com" || request.url?.host == "content.dropboxapi.com"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func respond(status: Int, json: [String: Any]? = nil, data: Data? = nil) {
        let body = data ?? (json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func argPath() -> String {
        guard let header = request.value(forHTTPHeaderField: "Dropbox-API-Arg"),
              let json = try? JSONSerialization.jsonObject(with: Data(header.utf8)) as? [String: Any] else {
            return ""
        }
        return json["path"] as? String ?? ""
    }

    private func bodyData() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            out.append(buffer, count: read)
        }
        return out
    }

    private func bodyJSON() -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: bodyData()) as? [String: Any] else {
            return [:]
        }
        return json
    }

    override func startLoading() {
        let path = request.url?.path ?? ""
        switch path {
        case "/2/files/list_folder":
            let folder = bodyJSON()["path"] as? String ?? ""
            if Self.files[folder] != nil {
                respond(status: 409, json: ["error_summary": "path/not_folder/"])
                return
            }
            guard Self.folders.contains(folder) else {
                respond(status: 409, json: ["error_summary": "path/not_found/"])
                return
            }
            var entries: [[String: Any]] = []
            for (filePath, value) in Self.files where parent(of: filePath) == folder {
                entries.append(entryJSON(path: filePath, rev: value.1, tag: "file"))
            }
            for sub in Self.folders where sub != folder && parent(of: sub) == folder {
                entries.append(entryJSON(path: sub, rev: nil, tag: "folder"))
            }
            respond(status: 200, json: ["entries": entries, "has_more": false])
        case "/2/files/get_metadata":
            let target = bodyJSON()["path"] as? String ?? ""
            if let value = Self.files[target] {
                respond(status: 200, json: entryJSON(path: target, rev: value.1, tag: "file"))
            } else if Self.folders.contains(target) {
                respond(status: 200, json: entryJSON(path: target, rev: nil, tag: "folder"))
            } else {
                respond(status: 409, json: ["error_summary": "path/not_found/"])
            }
        case "/2/files/create_folder_v2":
            let folder = bodyJSON()["path"] as? String ?? ""
            if Self.folders.contains(folder) {
                respond(status: 409, json: ["error_summary": "path/conflict/folder/"])
            } else {
                Self.folders.insert(folder)
                respond(status: 200, json: ["metadata": entryJSON(path: folder, rev: nil, tag: "folder")])
            }
        case "/2/files/delete_v2":
            let target = bodyJSON()["path"] as? String ?? ""
            if Self.files.removeValue(forKey: target) != nil {
                respond(status: 200, json: ["metadata": entryJSON(path: target, rev: nil, tag: "file")])
            } else {
                respond(status: 409, json: ["error_summary": "path_lookup/not_found/"])
            }
        case "/2/files/upload":
            let target = argPath()
            Self.revCounter += 1
            let rev = "rev\(Self.revCounter)"
            Self.files[target] = (bodyData(), rev)
            respond(status: 200, json: entryJSON(path: target, rev: rev, tag: "file"))
        case "/2/files/download":
            let target = argPath()
            if let value = Self.files[target] {
                respond(status: 200, data: value.0)
            } else {
                respond(status: 409, json: ["error_summary": "path/not_found/"])
            }
        default:
            respond(status: 404, json: ["error_summary": "unknown/"])
        }
    }

    override func stopLoading() {}

    private func parent(of path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return "" }
        let parent = String(trimmed[..<slash])
        return parent.isEmpty ? "" : parent
    }

    private func entryJSON(path: String, rev: String?, tag: String) -> [String: Any] {
        var json: [String: Any] = [
            ".tag": tag,
            "name": path.split(separator: "/").last.map(String.init) ?? "",
            "path_display": path,
            "server_modified": "2026-12-15T00:00:00Z",
        ]
        if let rev { json["rev"] = rev }
        return json
    }
}

final class BearyDropboxTests: XCTestCase {

    private var client: BearyDropboxClient!

    override func setUp() {
        super.setUp()
        BearyDropboxStubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BearyDropboxStubURLProtocol.self]
        client = BearyDropboxClient(
            session: URLSession(configuration: config),
            tokenStore: BearyDropboxInMemoryTokenStore(),
            fixedAccessToken: "test-access-token"
        )
    }

    private func awaitResult<T>(_ body: (@escaping (Result<T, APIError>) -> Void) -> Void) -> Result<T, APIError> {
        let exp = expectation(description: "async")
        var outcome: Result<T, APIError>!
        body { result in
            outcome = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        return outcome
    }

    func testFolderPutListGetDelete() {
        // 根目录大写 /Beary（Li 定）。
        XCTAssertEqual(BearyWebDAVSync.Backend.dropbox.rootPath, "/Beary")
        XCTAssertEqual(BearyWebDAVSync.Backend.webdav.rootPath, "/Beary")

        let mkcol: Result<Void, APIError> = awaitResult { client.mkcol(path: "/Beary", completion: $0) }
        XCTAssertNoThrow(try mkcol.get())
        // 已存在幂等成功。
        let mkcolAgain: Result<Void, APIError> = awaitResult { client.mkcol(path: "/Beary", completion: $0) }
        XCTAssertNoThrow(try mkcolAgain.get())
        _ = awaitResult { (done: @escaping (Result<Void, APIError>) -> Void) in
            client.mkcol(path: "/Beary/entries", completion: done)
        } as Result<Void, APIError>

        let put: Result<String?, APIError> = awaitResult {
            client.put(path: "/Beary/entries/a.json", data: Data("{}".utf8),
                       mimeType: "application/json", completion: $0)
        }
        XCTAssertEqual(try? put.get(), "rev1")

        let list: Result<[BearyWebDAVResource], APIError> = awaitResult {
            client.propfind(path: "/Beary/entries", completion: $0)
        }
        let resources = try? list.get()
        XCTAssertEqual(resources?.count, 1)
        XCTAssertEqual(resources?.first?.etag, "rev1")
        XCTAssertEqual(resources?.first?.isCollection, false)
        XCTAssertNotNil(resources?.first?.lastModified)

        // propfind 文件路径回单条（验存在语义）。
        let single: Result<[BearyWebDAVResource], APIError> = awaitResult {
            client.propfind(path: "/Beary/entries/a.json", completion: $0)
        }
        XCTAssertEqual((try? single.get())?.count, 1)

        let get: Result<Data, APIError> = awaitResult {
            client.get(path: "/Beary/entries/a.json", completion: $0)
        }
        XCTAssertEqual(try? get.get(), Data("{}".utf8))

        let delete: Result<Void, APIError> = awaitResult {
            client.delete(path: "/Beary/entries/a.json", completion: $0)
        }
        XCTAssertNoThrow(try delete.get())
        // 删不存在幂等成功。
        let deleteAgain: Result<Void, APIError> = awaitResult {
            client.delete(path: "/Beary/entries/a.json", completion: $0)
        }
        XCTAssertNoThrow(try deleteAgain.get())

        let missing: Result<Data, APIError> = awaitResult {
            client.get(path: "/Beary/entries/a.json", completion: $0)
        }
        if case .failure(.notFound) = missing {} else {
            XCTFail("expected notFound, got \(missing)")
        }
    }

    func testOAuthFlowAndCallback() {
        let flow = BearyDropboxOAuth.makeFlow()
        XCTAssertNotNil(flow)
        let url = flow!.authorizeURL.absoluteString
        XCTAssertTrue(url.contains("code_challenge_method=S256"))
        XCTAssertTrue(url.contains("token_access_type=offline"))
        XCTAssertTrue(url.contains("client_id=\(BearyDropboxConfig.appKey)"))

        let callback = URL(string: "\(BearyDropboxConfig.redirectURI)?code=abc123&state=\(flow!.state)")!
        XCTAssertEqual(BearyDropboxOAuth.code(from: callback, expectedState: flow!.state), "abc123")
        let wrongState = URL(string: "\(BearyDropboxConfig.redirectURI)?code=abc123&state=nope")!
        XCTAssertNil(BearyDropboxOAuth.code(from: wrongState, expectedState: flow!.state))
    }

    func testAsciiEscapedArg() {
        XCTAssertEqual(BearyDropboxClient.asciiEscaped("{\"path\":\"/Beary/\u{65e5}\u{8bb0}.json\"}"),
                       "{\"path\":\"/Beary/\\u65e5\\u8bb0.json\"}")
    }

    func testRoutingDropboxFirst() {
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(
                iCloudAvailable: true, lanAvailable: true, firstSyncConfirmed: true,
                webdavAvailable: true, dropboxAvailable: true),
            .dropbox)
        XCTAssertEqual(
            BearySyncRouter.selectTransportKind(
                iCloudAvailable: true, lanAvailable: false, firstSyncConfirmed: false,
                webdavAvailable: true, dropboxAvailable: false),
            .webdav)
    }

    func testSyncLogAndPreferencesDefaults() {
        XCTAssertTrue(BearySyncPreferences.launchSync)
        XCTAssertTrue(BearySyncPreferences.saveSync)
        BearySyncLog.record(road: .dropbox, succeeded: true)
        let entries = BearySyncLog.entries()
        XCTAssertEqual(entries.first?.road, "dropbox")
        XCTAssertEqual(entries.first?.succeeded, true)
    }
}
