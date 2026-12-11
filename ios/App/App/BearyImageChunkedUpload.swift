// BearyImageChunkedUpload.swift
//
// DNG 原图分片上传客户端（2026-12-11 ProRAW/DNG 支持）：仿
// BearyVideoDiary.upload 的分片模式——init → 顺序传片 → complete，
// 信号量同步、每片重试 maxPartAttempts 次；区别：图片不持久化续传态
// （失败即回落压缩，重试即建新会话），也不走视频的 Plus 门
// （图片服务端从不设 Plus 门，原图门只在 App 侧 BearyPlusGate，
// 内测期全开）。
//
// 分片是必需的，不是可选优化：12MP ProRAW 约 25MB、48MP 约 75MB，
// 现有单发 base64 JSON 路（5MB 上限）扛不住（Workers 请求体 100MB
// 上限、atob＋逐字节复制的 CPU/内存、App 侧 base64 内存）。单片
// 5MB（BearyVideoDiary.originalPartBytes），单片超时 300s
// （BearyVideoDiary.partTimeout）。
//
// 只对 DNG 走分片；HEIC/JPEG/PNG/WebP 原图一字不动（仍单发、5MB
// 上限）。服务端 500MB 声明上限是防滥用安全 bound（真实 ProRAW
// ≤约 75MB），产品口径仍是不限大小（2026-12-11 Li 定取消 5MB 上限）。
//
// 约定：调用方传的 fileURL 须是已剥 GPS 的暂存文件（编辑器路写
// tmp、补传路用 stagedURL 副本）；本文件不读 .orig、不剥 GPS。

import Foundation

/// DNG 原图分片上传（init → 顺序传片 → complete），与视频分片同款
/// 信号量同步模式；失败即整单失败（调用方回落压缩，不续传）。
enum BearyImageChunkedUpload {

    enum UploadError: Error {
        /// 服务端接口未部署（404）或不可达：调用方回落压缩（不重试）。
        case unavailable
        /// 网络错误：调用方回落压缩。
        case network
        /// 服务端回包缺 key（init/complete 未给 key）：调用方回落压缩。
        case missingKey
        /// 调用方取消（代次变了或被删）：静默丢弃，不 toast。
        case cancelled
        /// 文件不存在/读失败：调用方回落压缩。
        case fileMissing
    }

    /// DNG 分片上传：
    /// - fileURL：已剥 GPS 的 DNG 暂存文件（调用方负责删）。
    /// - width/height：CGImageSource 读到的像素尺寸。
    /// - fileSize：文件字节数（须与 init 申报 size 一致）。
    /// - thumbData：480px JPEG 缩略图（随 init 上传，存 _t key）。
    /// - liveVideoData：仅编辑器路实况照片的 mov（≤20MB），
    ///   补传路传 nil（实况已随压缩版上过）。
    /// - progress：已传字节/总字节（调用方接 updateUploadProgress）。
    /// - onTask：每次发起请求时回传任务句柄（调用方存 item.uploadTask）。
    /// - isCancelled：代次守卫（调用方按 token.generation 比对）。
    /// - completion：主线程回；成功回 UploadResponse（key/liveKey），
    ///   失败回 UploadError。
    static func upload(
        fileURL: URL,
        width: Int,
        height: Int,
        fileSize: Int,
        thumbData: Data,
        liveVideoData: Data? = nil,
        progress: @escaping (Int64, Int64) -> Void,
        onTask: @escaping (URLSessionTask) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<UploadResponse, UploadError>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let finish: (Result<UploadResponse, UploadError>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            guard !isCancelled() else { finish(.failure(.cancelled)); return }
            guard !thumbData.isEmpty else {
                finish(.failure(.fileMissing)); return
            }
            let thumbDataUrl = "data:image/jpeg;base64,\(thumbData.base64EncodedString())"
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                finish(.failure(.fileMissing)); return
            }
            let api = BearyAPI.shared
            var initResponse: ImageUploadInitResponse?
            let initSemaphore = DispatchSemaphore(value: 0)
            let initTask = api.uploadImageInit(size: fileSize, width: width, height: height, thumb: thumbDataUrl) { result in
                switch result {
                case .success(let response): initResponse = response
                case .failure: initResponse = nil
                }
                initSemaphore.signal()
            }
            if let initTask { onTask(initTask) }
            // 与视频分片同款：信号量带超时等（请求本身也有 partTimeout，
            // 双保险；超时后 initResponse 仍为 nil，按未部署处理）。
            _ = initSemaphore.wait(timeout: .now() + BearyVideoDiary.partTimeout)
            guard !isCancelled() else {
                if let uploadId = initResponse?.uploadId { abort(uploadId: uploadId) }
                finish(.failure(.cancelled)); return
            }
            guard let uploadId = initResponse?.uploadId, !uploadId.isEmpty else {
                finish(.failure(.unavailable)); return
            }
            let partSize = BearyVideoDiary.originalPartBytes
            let totalParts = (fileSize + partSize - 1) / partSize
            var partEtags: [(partNumber: Int, etag: String)] = []
            var sentBytes: Int64 = 0
            for partNumber in 1...totalParts {
                if isCancelled() {
                    abort(uploadId: uploadId)
                    finish(.failure(.cancelled)); return
                }
                guard let chunk = readChunk(fileURL: fileURL, partIndex: partNumber - 1, partSize: partSize) else {
                    abort(uploadId: uploadId)
                    finish(.failure(.fileMissing)); return
                }
                var etag: String?
                var partSucceeded = false
                for _ in 0..<BearyVideoDiary.maxPartAttempts {
                    if isCancelled() {
                        abort(uploadId: uploadId)
                        finish(.failure(.cancelled)); return
                    }
                    let partSemaphore = DispatchSemaphore(value: 0)
                    let partTask = api.uploadImagePart(uploadId: uploadId, part: partNumber, data: chunk, uploadProgress: { sent, _ in
                        progress(sentBytes + sent, Int64(fileSize))
                    }) { result in
                        switch result {
                        case .success(let response): etag = response.etag
                        case .failure: etag = nil
                        }
                        partSemaphore.signal()
                    }
                    if let partTask { onTask(partTask) }
                    _ = partSemaphore.wait(timeout: .now() + BearyVideoDiary.partTimeout)
                    if let etag, !etag.isEmpty {
                        partSucceeded = true
                        break
                    }
                }
                guard partSucceeded, let etag, !etag.isEmpty else {
                    abort(uploadId: uploadId)
                    finish(.failure(.network)); return
                }
                partEtags.append((partNumber: partNumber, etag: etag))
                sentBytes += Int64(chunk.count)
                progress(sentBytes, Int64(fileSize))
            }
            guard !isCancelled() else {
                abort(uploadId: uploadId)
                finish(.failure(.cancelled)); return
            }
            var completeResponse: UploadResponse?
            let completeSemaphore = DispatchSemaphore(value: 0)
            let completeTask = api.uploadImageComplete(uploadId: uploadId, parts: partEtags, liveVideoData: liveVideoData) { result in
                switch result {
                case .success(let response): completeResponse = response
                case .failure: completeResponse = nil
                }
                completeSemaphore.signal()
            }
            if let completeTask { onTask(completeTask) }
            _ = completeSemaphore.wait(timeout: .now() + BearyVideoDiary.partTimeout)
            guard !isCancelled() else {
                finish(.failure(.cancelled)); return
            }
            guard let completeResponse, let key = completeResponse.key, !key.isEmpty else {
                finish(.failure(.missingKey)); return
            }
            finish(.success(completeResponse))
        }
    }

    /// fire-and-forget：中止分片会话（删服务端会话＋缩略图）。
    /// 只在 init 已拿到 uploadId 且上传中途失败/取消时调；
    /// complete 成功后不调（会话已结算）。
    static func abort(uploadId: String) {
        BearyAPI.shared.uploadImageAbort(uploadId: uploadId) { _ in }
    }

    /// 读一片（partIndex 从 0 开始）：只读该片字节，不整文件进内存。
    /// 读失败返 nil。
    private static func readChunk(fileURL: URL, partIndex: Int, partSize: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(partIndex * partSize))
            return try handle.read(upToCount: partSize)
        } catch {
            return nil
        }
    }
}
