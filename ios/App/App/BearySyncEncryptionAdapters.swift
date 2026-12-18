import Foundation

// 同步端到端加密片 3/4 适配器（对齐集成）：把片 1 容器与
// WebDAV/Dropbox 原始文件客户端接到迁移引擎的两个协议上。
//
// 路径口径：引擎逻辑路径是相对 /Beary 根的路径
// （entries/<年月>/<id>.json、trash/...、media/<sha>、
// meta/manifest.json），与片 2 装饰器 AAD 绑定的云端路径
// 只差 /Beary 前缀——迁移加密时 AAD 必须与装饰器一致，
// 否则迁完的文件同步引擎解不开。所以 cipher 的 AAD 路径
// 在此统一补 /Beary 前缀。
//
// 文件名加密（2026-12-19 补）：逻辑路径经片 1 确定性密文名
// 映射到云端（分桶保留、entries/trash 按密文名首字符分 32 个
// 子目录防单目录列举截断）；旧明文名双读，迁移引擎逐个改名
// 替换。相等性泄露已接受（只泄露还是同一个文件，保去重）。

final class BearySyncContainerCipher: BearySyncPayloadCipher {
    private let key: BearySyncMasterKey

    init(key: BearySyncMasterKey) {
        self.key = key
    }

    var keyID: String { key.keyIDHex }

    private func aadPath(_ logicalPath: String) -> String {
        "/Beary/" + logicalPath
    }

    func encrypt(_ plaintext: Data, logicalPath: String) throws -> Data {
        try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: aadPath(logicalPath))
    }

    func decrypt(_ ciphertext: Data, logicalPath: String) throws -> Data {
        try BearySyncEncryptionContainer.decrypt(
            ciphertext, key: key, logicalPath: aadPath(logicalPath))
    }

    func isEncrypted(_ data: Data) -> Bool {
        BearySyncEncryptionContainer.isEncrypted(data)
    }

    func headerKeyID(_ data: Data) -> String? {
        (try? BearySyncEncryptionContainer.inspectHeader(data))??.keyIDHex
    }

    func remotePath(forLogicalPath logicalPath: String) -> String {
        BearySyncEncryptionContainer.remotePath(
            forLogicalPath: logicalPath, key: key)
    }

    func logicalPath(forRemotePath remotePath: String) -> String? {
        BearySyncEncryptionContainer.logicalPath(
            forRemotePath: remotePath, key: key)
    }
}

/// WebDAV/Dropbox 原始客户端（不经加密装饰器）的文件口适配：
/// 迁移要直接搬运明文/密文容器本身，不能再被装饰器加解密一层。
final class BearySyncRemoteFileMigrationStore: BearySyncMigrationStore {
    private let client: BearyRemoteFileClient
    private let rootPath = "/Beary"

    init(client: BearyRemoteFileClient) {
        self.client = client
    }

    /// 当前开着的文件路原始客户端；都没开回 nil（iCloud 路
    /// 加密走 encPayload 字段，不走文件迁移）。
    static func makeForCurrentRoute() -> BearySyncRemoteFileMigrationStore? {
        if BearyWebDAVEnabled.isEnabled,
           let client = BearyWebDAVSettings.client() {
            return BearySyncRemoteFileMigrationStore(client: client)
        }
        if BearyDropboxEnabled.isEnabled, BearyDropboxAccount.isConnected {
            return BearySyncRemoteFileMigrationStore(client: BearyDropboxClient())
        }
        return nil
    }

    private func remote(_ logicalPath: String) -> String {
        rootPath + "/" + logicalPath
    }

    /// href（可能带服务端前缀如 /dav/Beary/...）归一成逻辑路径。
    private func logical(fromHref href: String) -> String? {
        let decoded = href.removingPercentEncoding ?? href
        guard let range = decoded.range(of: rootPath + "/") else { return nil }
        return String(decoded[range.upperBound...])
    }

    func list(prefix: String) async throws -> [BearySyncRemoteObject] {
        var objects: [BearySyncRemoteObject] = []
        var queue = [prefix]
        var visited: Set<String> = []
        while let dir = queue.popLast() {
            guard visited.insert(dir).inserted else { continue }
            let resources: [BearyWebDAVResource]
            do {
                resources = try await call { client.propfind(path: remote(dir), completion: $0) }
            } catch APIError.notFound {
                continue
            }
            for resource in resources {
                guard let path = logical(fromHref: resource.href) else { continue }
                if resource.isCollection {
                    if path != dir { queue.append(path) }
                } else {
                    objects.append(BearySyncRemoteObject(path: path, size: 0))
                }
            }
        }
        return objects.sorted { $0.path < $1.path }
    }

    func get(path: String) async throws -> Data? {
        do {
            return try await call { client.get(path: remote(path), completion: $0) }
        } catch APIError.notFound {
            return nil
        }
    }

    func put(path: String, data: Data) async throws {
        // 逐级建父目录：密文名子目录 entries/<首字符> 的父级
        // 可能还没建（迁移先于同步轮次跑时），只建一级会 409。
        var dir = ""
        for part in path.split(separator: "/").dropLast() {
            dir = dir.isEmpty ? String(part) : dir + "/" + part
            _ = try? await call { client.mkcol(path: remote(dir), completion: $0) }
        }
        _ = try await call {
            client.put(path: remote(path), data: data,
                       mimeType: "application/octet-stream",
                       progress: nil, completion: $0)
        }
    }

    func delete(path: String) async throws {
        do {
            try await call { client.delete(path: remote(path), completion: $0) }
        } catch APIError.notFound {
            // 幂等：已不存在算成功。
        }
    }

    private func call<T>(
        _ body: (@escaping (Result<T, APIError>) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            body { result in
                continuation.resume(with: result.mapError { $0 as Error })
            }
        }
    }
}
