import Foundation

/// 日记导入 AI 识别客户端（PR-B）：调 POST /api/import/analyze 拿字段映射表。
/// 只发文件结构与截断样本（≤3 条、各 ≤200 字），绝不发全文、不发照片；
/// 模型在服务端定，客户端不指定模型、不碰任何 key。
/// 会话走共享 cookie（BearyAPI.perform 同款：Origin 与 cookie 由它带）。
/// 401 不触发 onUnauthorized（perform 是原始请求，只回状态码），调用方
/// 按失败分支回落手动对字段页即可。
enum BearyDiaryImportAnalyze {

    /// 服务端回的字段映射（dateField／bodyField 缺失时不可用）。
    struct Mapping {
        var dateField: String?
        var titleField: String?
        var bodyField: String?
        var tagsField: String?
        var locationField: String?
        var confidence: Double

        var isUsable: Bool { dateField != nil && bodyField != nil }

        var fieldMapping: BearyDiaryImport.FieldMapping {
            BearyDiaryImport.FieldMapping(
                dateField: dateField, titleField: titleField, bodyField: bodyField,
                tagsField: tagsField, locationField: locationField)
        }
    }

    enum Failure: Error {
        case unauthorized
        case forbidden
        case badRequest
        case unavailable
        case rateLimited
        case modelError
        case network(Error)
        case invalidResponse
    }

    static let maxSamples = 3
    static let maxSampleLength = 200
    /// 低于此置信度不采信 AI 建议，改走纯手动对字段。
    static let lowConfidenceThreshold = 0.7

    static func analyze(
        fileKind: String,
        structure: [String: Any],
        samples: [String],
        completion: @escaping (Result<Mapping, Failure>) -> Void
    ) {
        let clippedSamples = samples
            .prefix(maxSamples)
            .map { String($0.prefix(maxSampleLength)) }
        let body: [String: Any] = [
            "fileKind": String(fileKind.prefix(64)),
            "structure": structure,
            "samples": clippedSamples,
        ]
        // perform 返回的 task 不需要保留：请求已 resume，回调里收结果。
        _ = BearyAPI.shared.perform(
            "/api/import/analyze", method: "POST", jsonBody: body, timeout: 20
        ) { data, status, error in
            if let error = error {
                completion(.failure(.network(error)))
                return
            }
            switch status {
            case 200:
                break
            case 401:
                completion(.failure(.unauthorized))
                return
            case 403:
                completion(.failure(.forbidden))
                return
            case 400:
                completion(.failure(.badRequest))
                return
            case 429:
                completion(.failure(.rateLimited))
                return
            case 502:
                completion(.failure(.modelError))
                return
            case 503:
                completion(.failure(.unavailable))
                return
            default:
                completion(.failure(.invalidResponse))
                return
            }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawMapping = json["mapping"] as? [String: Any] else {
                completion(.failure(.invalidResponse))
                return
            }
            let pick = { (key: String) -> String? in
                guard let value = rawMapping[key] as? String, !value.isEmpty else { return nil }
                return value
            }
            var confidence = (json["confidence"] as? NSNumber)?.doubleValue ?? 0.5
            if !confidence.isFinite { confidence = 0.5 }
            confidence = max(0, min(1, confidence))
            completion(.success(Mapping(
                dateField: pick("dateField"),
                titleField: pick("titleField"),
                bodyField: pick("bodyField"),
                tagsField: pick("tagsField"),
                locationField: pick("locationField"),
                confidence: confidence)))
        }
    }
}
