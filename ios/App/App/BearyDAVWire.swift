import Foundation
import CryptoKit
import os

// One request per ephemeral session. No URL cache, cookie jar, redirect, automatic
// credential lookup, decompression or unbounded dataTask completion buffer.
final class BearyDAVWire: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error { case invalid, denied, stale, conflict, retry, partial, limit, missing }
    struct Reply {
        let status: Int
        let data: Data
        let etag: String?
        var serverDate: String? = nil
        func strong() throws -> String {
            guard let etag, etag.utf8.count >= 2,
                  etag.first == "\"", etag.last == "\"",
                  etag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) })
            else { throw Failure.invalid }
            return etag
        }
    }
    static let maxBytes = 12 << 20
    static func directory(_ input: String) throws -> URL {
        guard let parts = URLComponents(string: input), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, host == host.lowercased(),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 443),
              !host.hasSuffix("."), !input.lowercased().contains("%2f"), !input.lowercased().contains("%5c"), !input.lowercased().contains("%25"), !input.contains("\\"),
              input.utf8.allSatisfy({ (33...126).contains($0) }),
              !parts.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              parts.path.hasSuffix("/"), parts.path.count > 1, !parts.path.contains("//"),
              parts.path.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }),
              let url = parts.url, url.absoluteString == input else { throw Failure.invalid }
        return url
    }

    private let done = DispatchSemaphore(value: 0)
    private let limit: Int
    private var bytes = Data()
    private var reply: Reply?
    private var failed = false
    private var timedOut = false
    private init(limit: Int) { self.limit = limit }

    static func request(_ config: BearyWebDAV.Config, _ owner: BearyWebDAV.Owner,
                        _ method: String, _ name: String, body: Data? = nil,
                        condition: String? = nil, limit: Int = maxBytes, pin: BearyEntrySyncStore.RowSnapshot? = nil,
                        writeCheck: Bool = false) throws -> Reply {
        guard !Thread.isMainThread, owner.current(),
              !config.user.isEmpty, !config.user.contains(":"), !config.password.isEmpty,
              !config.user.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !config.password.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              owner.grant.target == config.target, name.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }),
              limit > 0,limit <= maxBytes else { throw Failure.stale }
        var r = try makeRequest(base:directory(config.endpoint),method:method,name:name,body:body,condition:condition)
        r.setValue("Basic " + Data((config.user + ":" + config.password).utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        return try perform(r, limit: limit, protocolClass: nil, launch: { task in
            guard owner.current(), let source = pin else { return false }
            return owner.commit(source, install: {
                return owner.grant.launchAdmitted(task)
            })
        }, finish: owner.grant.finish, current: { owner.current() }, writeCheck: writeCheck)
    }

    enum WriteCheck: Error, Sendable {
        // Internal, non-sensitive categories. No endpoint, response, credentials
        // or server-provided strings are retained or shown to the user.
        enum Reason: Equatable, Sendable {
            case timeout, rateLimited, serverUnavailable, transport, interrupted
            case createStatus, replaceStatus, rejectionStatus, cleanupStatus
            case readBack, validatorMismatch, versionEvidence
        }
        case unsupported, inconclusive(Reason)
        var message: String {
            switch self {
            case .unsupported:
                return NSLocalizedString("settings.sync.dav_write_unsupported", comment: "")
            case .inconclusive:
                return NSLocalizedString("settings.sync.dav_write_inconclusive", comment: "")
            }
        }
    }

    // One short-lived proof in memory. Never persist credentials or a verdict.
    private typealias WriteProof = (scope: String, until: Date, uptime: DispatchTime)
    private static let proofLock = OSAllocatedUnfairLock<WriteProof?>(initialState: nil)
    static func forgetWriteProof() {
        proofLock.withLock { $0 = nil }
    }

    static func verifyWrites(_ config: BearyWebDAV.Config, _ owner: BearyWebDAV.Owner,
                             pin: BearyEntrySyncStore.RowSnapshot, current: () -> Bool) throws {
        let grant = owner.grant
        func admitted() -> Bool {
            current() && pin.current() && owner.current() && grant.target == config.target &&
                config.account == grant.account
        }
        guard admitted(), config.key.count == 32 else { throw Failure.stale }
        let identity = try JSONEncoder().encode([config.target, config.route.uuidString, config.user,
            config.password, String(describing: grant.auth), String(describing: grant.session),
            String(describing: grant.revision), String(describing: grant.route)])
        let scope = Data(HMAC<SHA256>.authenticationCode(for: identity,
            using: SymmetricKey(data: config.key))).base64EncodedString()
        if proofLock.withLock({
            guard let saved = $0, saved.scope == scope else { return false }
            return DispatchTime.now() < saved.uptime && Date() < saved.until
        }) { return }
        forgetWriteProof()
        let name = "beary14-test-" + UUID().uuidString.lowercased()
        try verifyWriteSequence { verb, body, condition in
            guard admitted() else { throw Failure.stale }
            return try request(config, owner, verb, name, body: body, condition: condition,
                               pin: pin, writeCheck: true)
        }
        guard admitted() else { throw Failure.stale }
        proofLock.withLock {
            $0 = (scope, Date().addingTimeInterval(300), DispatchTime.now() + .seconds(300))
        }
    }

    // Production and offline fixtures exercise the very same write sequence.
    // The caller admits every request; this helper has no credentials or I/O
    // except the supplied request function.
    private static func verifyWriteSequence(
        _ request: (String, Data?, String?) throws -> Reply
    ) throws {
        func send(_ verb: String, _ body: Data? = nil, _ condition: String? = nil) throws -> Reply {
            try request(verb, body, condition)
        }
        var sent = Set<Data>()
        var cleaned = false
        // A timeout can follow a successful PUT. Re-read even on that path.
        // Never delete a foreign, unverifiable or no-longer-authorized object.
        defer {
            if !cleaned, !sent.isEmpty, let check = try? send("GET"), check.status == 200,
               sent.contains(check.data), let tag = try? check.strong() {
                _ = try? send("DELETE", nil, tag)
            }
        }
        func verify(_ bytes: Data) throws -> String {
            let reply = try send("GET")
            guard reply.status == 200, reply.data == bytes else { throw WriteCheck.inconclusive(.readBack) }
            guard let tag = try? reply.strong() else { throw WriteCheck.unsupported }
            return tag
        }
        func contentTag(_ tag: String, _ bytes: Data) -> Bool {
            let value = String(tag.dropFirst().dropLast())
            return value.lowercased() == BearyWebDAV.hash(bytes) ||
                value == Data(SHA256.hash(data: bytes)).base64EncodedString()
        }
        func mustReject(_ bytes: Data, _ condition: String) throws {
            let reply = try send("PUT", bytes, condition)
            if (200..<300).contains(reply.status) { throw WriteCheck.unsupported }
            guard reply.status == 412 else { throw WriteCheck.inconclusive(.rejectionStatus) }
        }
        var bytes = Data(UUID().uuidString.utf8)
        sent.insert(bytes)
        var write = try send("PUT", bytes, "*")
        guard write.status == 201 else { throw WriteCheck.inconclusive(.createStatus) }
        // A strong PUT validator allows an immediate conditional replacement.
        // Servers omitting it still have the authenticated GET fallback.
        var tag: String
        if let initial = try? write.strong() { tag = initial }
        else { tag = try verify(bytes) }
        for _ in 0..<3 {
            let next = Data(UUID().uuidString.utf8)
            sent.insert(next)
            let changed = try send("PUT", next, tag)
            guard [200,204].contains(changed.status) else { throw WriteCheck.inconclusive(.replaceStatus) }
            let supplied = try? changed.strong()
            let fresh: String
            if let supplied { fresh = supplied }
            else { fresh = try verify(next) }
            if fresh == tag {
                guard try verify(next) == tag else { throw WriteCheck.inconclusive(.validatorMismatch) }
                throw WriteCheck.unsupported
            }
            let sameSecond = write.serverDate.map { $0.utf8.count == 29 && $0.hasSuffix(" GMT") && $0 == changed.serverDate } ?? false
            if sameSecond || (contentTag(tag, bytes) && contentTag(fresh, next)) {
                guard try verify(next) == fresh else { throw WriteCheck.inconclusive(.validatorMismatch) }
                try mustReject(bytes, "*")
                // ETags are opaque. A fixed "wrong" can be the actual current
                // strong ETag, making an honest server appear unsafe.
                var wrong = "beary-test-" + UUID().uuidString.lowercased()
                // At most two collisions: each extension is distinct from all
                // earlier candidates as well as the previous version.
                while "\"" + wrong + "\"" == fresh || "\"" + wrong + "\"" == tag {
                    wrong += "x"
                }
                try mustReject(bytes, "\"" + wrong + "\"")
                try mustReject(bytes, tag)
                guard try verify(next) == fresh else { throw WriteCheck.unsupported }
                let deleted = try send("DELETE", nil, fresh)
                guard [200,204].contains(deleted.status) else { throw WriteCheck.inconclusive(.cleanupStatus) }
                cleaned = true
                return
            }
            bytes = next
            write = changed
            tag = fresh
        }
        throw WriteCheck.inconclusive(.versionEvidence)
    }

    private static func makeRequest(base:URL,method:String,name:String,body:Data?,condition:String?) throws -> URLRequest {
        guard method == "PROPFIND" ? name.isEmpty : !name.isEmpty,
              method != "GET" || (body == nil && condition == nil),
              method != "PROPFIND" || condition == nil,
              ["GET","PUT","DELETE","PROPFIND"].contains(method),
              method != "DELETE" || (condition != nil && condition != "*" && body == nil),
              method != "PUT" || (condition != nil && body != nil),
              (body?.count ?? 0) <= maxBytes else { throw Failure.stale }
        if let condition,condition != "*" { _ = try Reply(status:200,data:Data(),etag:condition).strong() }
        let url = name.isEmpty ? base : base.appendingPathComponent(name)
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20) // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
        r.httpMethod = method
        r.httpBody = body
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        r.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        if let condition { r.setValue(condition, forHTTPHeaderField: condition == "*" ? "If-None-Match" : "If-Match") }
        if method == "PROPFIND" {
            r.setValue("0", forHTTPHeaderField: "Depth")
            r.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        } else if body != nil { r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        return r
    }
#if DEBUG
    static func verifyWritesFixture(_ request: (String, Data?, String?) throws -> Reply) throws {
        try verifyWriteSequence(request)
    }

    static func fixture(_ cls:URLProtocol.Type,method:String,body:Data?,condition:String?, writeCheck: Bool = false) throws -> Reply {
        let base = try directory("https://fixture.invalid/dav/") // local-first: allow offline URLProtocol test only
        let r = try makeRequest(base:base,method:method,name:method == "PROPFIND" ? "" : "beary14-head",body:body,condition:condition)
        return try perform(r,limit:65536,protocolClass:cls,launch:{ $0.resume();return true },finish:{ _ in },current:{ true },writeCheck:writeCheck)
    }
#endif

    private static func perform(_ r: URLRequest, limit: Int, protocolClass: URLProtocol.Type?,
                                launch: (URLSessionTask) -> Bool, finish: (URLSessionTask) -> Void,
                                current: () -> Bool, writeCheck: Bool = false) throws -> Reply {
        func retry(_ reason: WriteCheck.Reason) -> Error {
            if writeCheck { return WriteCheck.inconclusive(reason) }
            return Failure.retry
        }
        let delegate = BearyDAVWire(limit: limit)
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.urlCredentialStorage = nil
        settings.httpCookieStorage = nil
        settings.timeoutIntervalForResource = 35
        if let protocolClass { settings.protocolClasses = [protocolClass] }
        let session = URLSession(configuration: settings, delegate: delegate, delegateQueue: nil) // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: r) // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
        defer { finish(task) }
        guard launch(task) else { throw Failure.stale }
        guard delegate.done.wait(timeout: .now() + 38) == .success else { throw retry(.timeout) }
        guard let result = delegate.reply else { throw retry(delegate.timedOut ? .timeout : .transport) }
        guard current() else { throw retry(.interrupted) }
        switch result.status {
        case 401, 403: throw Failure.denied
        case 429: throw retry(.rateLimited)
        case 500...599: throw retry(.serverUnavailable)
        case 300...399: throw Failure.invalid
        default: return result
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failed = true
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else { completionHandler(.rejectProtectionSpace, nil) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
        guard !failed, data.count <= limit - bytes.count else {
            failed = true
            dataTask.cancel()
            return
        }
        bytes.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { // local-first: allow opt-in DAV HTTPS transport (docs/local-first.md)
        defer { done.signal() }
        timedOut = (error as? URLError)?.code == .timedOut
        guard !failed, error == nil, let response = task.response as? HTTPURLResponse,
              response.url == task.originalRequest?.url,
              response.value(forHTTPHeaderField: "Content-Range") == nil,
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { return }
        reply = Reply(status: response.statusCode, data: bytes, etag: response.value(forHTTPHeaderField: "ETag"),
                          serverDate: response.value(forHTTPHeaderField: "Date"))
    }
}

// Index traversal uses authenticated immutable parent links. No server listing
// establishes absence. Only a positive DAV collection response is accepted.
final class BearyDAVCollection: NSObject, XMLParserDelegate {
    private var path = [String]()
    private var value = ""
    private var href: String?
    private var valid = true
    private var responses = 0
    private var groups = 0
    private var typeSeen = false
    private var collection = false
    private var status:Int?
    private var accepted = false
    private var prop = false
    private var ignoredDepth:Int?
    static func verify(_ data:Data,base:URL) -> Bool {
        guard data.count <= 65536,!data.contains(0),let text = String(data:data,encoding:.utf8),
              !text.contains("<!"),!text.contains("&") else { return false }
        let parser = XMLParser(data:data),d = BearyDAVCollection()
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = d
        guard parser.parse(),d.valid,d.responses == 1,d.accepted,d.path.isEmpty,
              let href = d.href,let parts = URLComponents(url:base,resolvingAgainstBaseURL:false) else { return false }
        return href == base.absoluteString || href == parts.percentEncodedPath
    }
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String] = [:]) {
        path.append(name);value = ""
        guard path.count <= 12 else { valid = false;parser.abortParsing();return }
        if ignoredDepth != nil { return }
        let loc = path.joined(separator:"/")
        if path.count == 5 && path[3] == "prop" && (name != "resourcetype" || namespaceURI != "DAV:") {
            ignoredDepth = path.count;return
        }
        guard namespaceURI == "DAV:" else { valid = false;return }
        switch loc {
        case "multistatus":break
        case "multistatus/response":responses += 1
        case "multistatus/response/href":if href != nil { valid = false }
        case "multistatus/response/propstat":
            groups += 1;status = nil;typeSeen = false;collection = false;prop = false
            if groups > 32 { valid = false }
        case "multistatus/response/propstat/prop":if prop { valid = false };prop = true
        case "multistatus/response/propstat/prop/resourcetype":if typeSeen || accepted { valid = false };typeSeen = true
        case "multistatus/response/propstat/prop/resourcetype/collection":if collection { valid = false };collection = true
        case "multistatus/response/propstat/status":if status != nil { valid = false }
        default:valid = false
        }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) { if ignoredDepth == nil { value += string } }
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        defer { if !path.isEmpty { path.removeLast() };value = "" }
        if let depth = ignoredDepth { if depth == path.count { ignoredDepth = nil };return }
        let text = value.trimmingCharacters(in:.whitespacesAndNewlines)
        switch name {
        case "href":href = text
        case "status":
            let fields = text.split(whereSeparator:{ $0 == " " || $0 == "\t" })
            guard fields.count >= 2,["HTTP/1.1","HTTP/1.0","HTTP/2"].contains(String(fields[0])),fields[1].count == 3,
                  let code = Int(fields[1]),(100...599).contains(code) else { valid = false;return }
            status = code
        case "propstat":
            guard prop,let status else { valid = false;return }
            if typeSeen { if collection && status == 200 { accepted = true } else { valid = false } }
        default:if !text.isEmpty { valid = false }
        }
    }
}
