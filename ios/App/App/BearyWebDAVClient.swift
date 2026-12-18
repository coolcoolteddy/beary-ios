import Foundation

// ===== WebDAV 同步：最小 WebDAV 客户端 =====
//
// 只实现 beary 需要的五个动词：PROPFIND（Depth:1，列目录拿 etag 与
// Last-Modified）、GET、PUT、DELETE、MKCOL。零新增依赖，纯 URLSession。
// 认证是 HTTP Basic（账号＋密码），密码只存在钥匙串、从不落盘明文。
// v1 只认带有效证书的 https——自签名证书会被 ATS 拦下，不做手动信任。
//
// 错误口径（调用方按它分流，不静默重试）：
//   401 / 403 -> .unauthorized（账号密码错，或该套餐不支持 WebDAV；
//     设置页据此明说原因、停下等用户处理）；
//   404 -> .notFound；429 / 507 -> .http(429 / 507)（调用方等下一轮）；
//   其余 HTTP 状态 -> .http(status)；建连失败 -> .network。
// PUT / DELETE 遇到 404 按幂等算成功（目标态已达成）。

/// PROPFIND 一条资源：文件或文件夹。
struct BearyWebDAVResource: Equatable {
    /// 解码后的完整路径（如 /dav/Beary/entries/dav-....json）。
    let href: String
    /// 去掉引号与 W/ 前缀的 etag；服务器不给即 nil。
    let etag: String?
    /// getlastmodified（RFC 1123）；服务器不给即 nil。
    let lastModified: Date?
    /// resourcetype 含 collection。
    let isCollection: Bool
}

/// URLSessionTaskDelegate：只做上传进度转发。下载与完成回调仍走
/// completionHandler 任务，不与 delegate 冲突。
private final class BearyWebDAVProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var progressHandlers: [Int: (Int64, Int64) -> Void] = [:]

    func register(task: URLSessionTask, progress: ((Int64, Int64) -> Void)?) {
        guard let progress else { return }
        lock.lock()
        progressHandlers[task.taskIdentifier] = progress
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock()
        let handler = progressHandlers[task.taskIdentifier]
        lock.unlock()
        handler?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        progressHandlers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
    }
}

/// 文件型网盘客户端口：WebDAV 与 Dropbox 共用同一套同步引擎
/// （BearyWebDAVSync），引擎只认这组动词。propfind 列目录拿
/// etag/Last-Modified（path 是文件时回单条，验存在用）；put/putFile
/// 回新 etag（服务器不给即 nil）；delete/mkcol 幂等（目标态已达成
/// 算成功）。
protocol BearyRemoteFileClient: AnyObject {
    func propfind(path: String, completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void)
    func get(path: String, completion: @escaping (Result<Data, APIError>) -> Void)
    func download(path: String, completion: @escaping (Result<URL, APIError>) -> Void)
    func put(path: String, data: Data, mimeType: String, progress: ((Int64, Int64) -> Void)?, completion: @escaping (Result<String?, APIError>) -> Void)
    func putFile(path: String, fileURL: URL, mimeType: String, progress: ((Int64, Int64) -> Void)?, completion: @escaping (Result<String?, APIError>) -> Void)
    func delete(path: String, completion: @escaping (Result<Void, APIError>) -> Void)
    func mkcol(path: String, completion: @escaping (Result<Void, APIError>) -> Void)
}

final class BearyWebDAVClient: BearyRemoteFileClient {

    let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private let progressDelegate = BearyWebDAVProgressDelegate()

    /// - baseURL: 服务商根（如 https://dav.jianguoyun.com/dav/），末尾斜杠可有可无。
    /// - session: 测试注入（URLProtocol stub）；不传即自建 ephemeral 会话。
    init(baseURL: URL, username: String, password: String, session: URLSession? = nil) {
        var normalized = baseURL.absoluteString
        while normalized.hasSuffix("/") { normalized.removeLast() }
        self.baseURL = URL(string: normalized) ?? baseURL
        self.username = username
        self.password = password
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config, delegate: progressDelegate, delegateQueue: nil)
        }
    }

    // MARK: - 路径

    /// path 如 "/Beary/entries/x.json" 或 "Beary/entries/x.json"；
    /// 每段单独 append，斜杠与特殊字符由系统编码。
    func url(for path: String) -> URL {
        var url = baseURL
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        return url
    }

    private func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        // 纵深防御：非 https 不带 Basic 凭据（ATS 之外再拦一层，
        // 上层误传 http 地址时密码不走明文）。
        guard request.url?.scheme?.lowercased() == "https" else { return request }
        let credentials = Data("\(username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - PROPFIND

    /// Depth:1 列目录。成功只认 207；其余按错误口径映射。
    func propfind(path: String, completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.propfindBody.utf8)
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network(URLError(.badServerResponse))))
                return
            }
            switch http.statusCode {
            case 207:
                guard let data else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(
                        DecodingError.Context(codingPath: [], debugDescription: "empty PROPFIND body")))))
                    return
                }
                completion(.success(Self.parseMultistatus(data)))
            case 401, 403:
                completion(.failure(.unauthorized))
            case 404:
                completion(.failure(.notFound))
            default:
                completion(.failure(.http(http.statusCode, nil)))
            }
        }
        task.resume()
    }

    private static let propfindBody = """
        <?xml version="1.0" encoding="utf-8" ?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:getetag/>
            <D:getlastmodified/>
            <D:resourcetype/>
          </D:prop>
        </D:propfind>
        """

    /// 纯函数：multistatus XML -> 资源列表（不做网络，单测直接覆盖）。
    /// 元素名按后缀匹配（D:href 与 href 都认）；href 做百分号解码。
    static func parseMultistatus(_ data: Data) -> [BearyWebDAVResource] {
        let parser = BearyWebDAVMultistatusParser(data: data)
        return parser.resources
    }

    // MARK: - GET / 下载

    /// 读小文件（日记／回收站 JSON）进内存。
    func get(path: String, completion: @escaping (Result<Data, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "GET"
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network(URLError(.badServerResponse))))
                return
            }
            switch http.statusCode {
            case 200:
                completion(.success(data ?? Data()))
            case 401, 403:
                completion(.failure(.unauthorized))
            case 404:
                completion(.failure(.notFound))
            default:
                completion(.failure(.http(http.statusCode, nil)))
            }
        }
        task.resume()
    }

    /// 下载大文件（媒体）到临时文件，不进内存；调用方用完即删。
    func download(path: String, completion: @escaping (Result<URL, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "GET"
        let task = session.downloadTask(with: request) { tempURL, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network(URLError(.badServerResponse))))
                return
            }
            switch http.statusCode {
            case 200:
                guard let tempURL else {
                    completion(.failure(.network(URLError(.badServerResponse))))
                    return
                }
                // downloadTask 的临时文件在回调返回后被系统清理：
                // 先移到自有临时文件再交调用方，调用方用完即删。
                let stable = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beary-webdav-\(UUID().uuidString)")
                do {
                    try FileManager.default.moveItem(at: tempURL, to: stable)
                } catch {
                    completion(.failure(.network(error)))
                    return
                }
                completion(.success(stable))
            case 401, 403:
                completion(.failure(.unauthorized))
            case 404:
                completion(.failure(.notFound))
            default:
                completion(.failure(.http(http.statusCode, nil)))
            }
        }
        task.resume()
    }

    // MARK: - PUT / DELETE / MKCOL

    /// 写小文件。成功返回响应 ETag（去引号后；没有即 nil）。
    /// 200 / 201 / 204 都算成功；401/403 -> .unauthorized；其余 -> .http。
    func put(path: String, data: Data, mimeType: String, progress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<String?, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "PUT"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        let task = session.uploadTask(with: request, from: data) { _, response, error in
            self.finishUpload(response: response, error: error, completion: completion)
        }
        progressDelegate.register(task: task, progress: progress)
        progress?(0, Int64(data.count))
        task.resume()
    }

    /// 从磁盘流式上传大文件（视频），整文件不进内存。
    func putFile(path: String, fileURL: URL, mimeType: String, progress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<String?, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "PUT"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        let task = session.uploadTask(with: request, fromFile: fileURL) { _, response, error in
            self.finishUpload(response: response, error: error, completion: completion)
        }
        progressDelegate.register(task: task, progress: progress)
        task.resume()
    }

    private func finishUpload(response: URLResponse?, error: Error?, completion: @escaping (Result<String?, APIError>) -> Void) {
        if let error {
            completion(.failure(.network(error)))
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completion(.failure(.network(URLError(.badServerResponse))))
            return
        }
        switch http.statusCode {
        case 200, 201, 204:
            completion(.success(Self.cleanETag(http.value(forHTTPHeaderField: "ETag"))))
        case 401, 403:
            completion(.failure(.unauthorized))
        case 404:
            completion(.failure(.notFound))
        default:
            completion(.failure(.http(http.statusCode, nil)))
        }
    }

    /// 删文件。404 按幂等算成功（目标态已达成）。
    func delete(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "DELETE"
        let task = session.dataTask(with: request) { _, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network(URLError(.badServerResponse))))
                return
            }
            switch http.statusCode {
            case 200, 204, 404:
                completion(.success(()))
            case 401, 403:
                completion(.failure(.unauthorized))
            default:
                completion(.failure(.http(http.statusCode, nil)))
            }
        }
        task.resume()
    }

    /// 建文件夹。201 算成功；405 是已存在，同样算成功；409 是父目录缺失。
    func mkcol(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: path)))
        request.httpMethod = "MKCOL"
        let task = session.dataTask(with: request) { _, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network(URLError(.badServerResponse))))
                return
            }
            switch http.statusCode {
            case 201, 405:
                completion(.success(()))
            case 401, 403:
                completion(.failure(.unauthorized))
            default:
                completion(.failure(.http(http.statusCode, nil)))
            }
        }
        task.resume()
    }

    /// 移动／改名（旧小写根目录迁移用）。Destination 须绝对 URL；
    /// Overwrite: F 表示目标已存在即失败（412），不覆盖已有数据。
    /// 201 / 204 算成功；404 是源不存在。
    func move(from source: String, to destination: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        var request = authorized(URLRequest(url: url(for: source)))
        request.httpMethod = "MOVE"
        request.setValue(url(for: destination).absoluteString, forHTTPHeaderField: "Destination")
        request.setValue("F", forHTTPHeaderField: "Overwrite")
        let task = session.dataTask(with: request) { _, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network(URLError(.badServerResponse))))
                return
            }
            switch http.statusCode {
            case 201, 204:
                completion(.success(()))
            case 401, 403:
                completion(.failure(.unauthorized))
            case 404:
                completion(.failure(.notFound))
            default:
                completion(.failure(.http(http.statusCode, nil)))
            }
        }
        task.resume()
    }

    // MARK: - ETag

    /// 去掉弱校验前缀 W/ 与两侧引号；空串即 nil。
    static func cleanETag(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix("W/") { value = String(value.dropFirst(2)) }
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value.isEmpty ? nil : value
    }
}

// MARK: - multistatus 解析

/// XMLParser 包装：只取 response/href/getetag/getlastmodified/
/// resourcetype>collection 四组值；其余元素忽略。
private final class BearyWebDAVMultistatusParser: NSObject, XMLParserDelegate {
    private(set) var resources: [BearyWebDAVResource] = []
    private var currentHref: String?
    private var currentETag: String?
    private var currentLastModified: String?
    private var currentIsCollection = false
    private var currentText = ""
    private var currentElement = ""
    private var inResponse = false
    /// 一份清单共用一个 formatter：逐条新建 DateFormatter 在
    /// 700 条清单上是秒级开销，CI 负载下能把整轮拖过测试超时
    /// （2026-12-16 main CI 阈值用例 30 秒超时实证）。
    private let rfc1123Formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    init(data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        currentText = ""
        if elementName.hasSuffix("response") {
            inResponse = true
            currentHref = nil
            currentETag = nil
            currentLastModified = nil
            currentIsCollection = false
        } else if inResponse && elementName.hasSuffix("collection") {
            currentIsCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard inResponse else { return }
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName.hasSuffix("href") {
            currentHref = text.removingPercentEncoding ?? text
        } else if elementName.hasSuffix("getetag") {
            currentETag = BearyWebDAVClient.cleanETag(text)
        } else if elementName.hasSuffix("getlastmodified") {
            currentLastModified = text
        } else if elementName.hasSuffix("response") {
            if let href = currentHref, !href.isEmpty {
                resources.append(BearyWebDAVResource(
                    href: href,
                    etag: currentETag,
                    lastModified: currentLastModified.flatMap { rfc1123Date($0) },
                    isCollection: currentIsCollection
                ))
            }
            inResponse = false
        }
        currentText = ""
    }

    private func rfc1123Date(_ string: String) -> Date? {
        rfc1123Formatter.date(from: string)
    }
}
