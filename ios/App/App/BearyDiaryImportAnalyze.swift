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

    /// 云端分析同意记录（按账号）：明示同意过才允许发请求；
    /// 调用方每次导入仍须先明示、用户点确认才调本客户端。
    /// 同意记录的 UserDefaults key（唯一出处；按账号拼后缀，键值与旧版逐字相同）。
    private static func consentKey(accountId: Int) -> String {
        "beary_import_ai_consent_\(accountId)"
    }

    static func hasConsent(accountId: Int) -> Bool {
        UserDefaults.standard.bool(forKey: consentKey(accountId: accountId))
    }

    static func recordConsent(accountId: Int) {
        UserDefaults.standard.set(true, forKey: consentKey(accountId: accountId))
    }

    static let maxSamples = BearyDiaryImportDesensitize.maxPayloadSamples
    static let maxSampleLength = BearyDiaryImportDesensitize.maxPayloadSampleLength
    /// 低于此置信度不采信 AI 建议，改走纯手动对字段。
    static let lowConfidenceThreshold = 0.7

    /// segment 切篇结果：entries 是行号区间（1-based 闭区间，指原文行），
    /// mapping 与 map 模式同形（值是行种类名）；isUsable 只要求有切篇，
    /// 置信度由调用方按 lowConfidenceThreshold 另行判断（与 map 模式同口径）。
    struct SegmentEntry {
        var startLine: Int
        var endLine: Int
        var date: String?
        var title: String?
    }

    struct SegmentResult {
        var entries: [SegmentEntry]
        var mapping: Mapping

        var isUsable: Bool { !entries.isEmpty }
    }

    static func analyze(
        structure: BearyDiaryImport.UnrecognizedStructure,
        authorized: () -> Bool,
        completion: @escaping (Result<Mapping, Failure>) -> Void
    ) {
        // Typed request boundary covers both initial mapping and retry.
        // Do not even derive outbound schema/sample data for private rows.
        guard structure.allowsCloudAnalysis else {
            completion(.failure(.forbidden))
            return
        }
        guard authorized() else {
            completion(.failure(.unauthorized))
            return
        }
        guard let sample = structure.aiMappingSample else {
            completion(.failure(.invalidResponse))
            return
        }
        post(fileKind: structure.fileKind, mode: nil, structure: sample.structure, samples: sample.samples, authorized: authorized) { result in
            switch result {
            case .failure(let failure):
                completion(.failure(failure))
            case .success(let json):
                guard let rawMapping = json["mapping"] as? [String: Any] else {
                    completion(.failure(.invalidResponse))
                    return
                }
                guard let decoded = sample.plan.decodeMapping(rawMapping) else {
                    completion(.failure(.invalidResponse))
                    return
                }
                let mapping = parseMapping(decoded, confidenceJSON: json)
                completion(.success(mapping))
            }
        }
    }

    /// segment 模式：只发脱敏后的结构与截断样本；回切篇位置＋字段映射。
    /// A malformed line-coordinate reply invalidates the automatic plan.
    /// Returned metadata is never diary content; source validation/building
    /// happens locally for the full visible original document.
    static func segment(
        fileKind: String,
        structure: [String: Any],
        samples: [String],
        authorized: () -> Bool,
        completion: @escaping (Result<SegmentResult, Failure>) -> Void
    ) {
        post(fileKind: fileKind, mode: "segment", structure: structure, samples: samples, authorized: authorized) { result in
            switch result {
            case .failure(let failure):
                completion(.failure(failure))
            case .success(let json):
                guard let rawMapping = json["mapping"] as? [String: Any] else {
                    completion(.failure(.invalidResponse))
                    return
                }
                let mapping = parseMapping(rawMapping, confidenceJSON: json)
                guard let rawEntries = json["entries"] as? [[String: Any]],
                      !rawEntries.isEmpty,
                      rawEntries.count <= BearyImportSegmentSource.maxSegments else {
                    completion(.failure(.invalidResponse))
                    return
                }
                var entries: [SegmentEntry] = []
                for raw in rawEntries {
                    guard let start = BearyImportSegmentSource.exactPositiveIndex(raw["startLine"]),
                          let end = BearyImportSegmentSource.exactPositiveIndex(raw["endLine"]),
                          end >= start else {
                        completion(.failure(.invalidResponse))
                        return
                    }
                    // Do not carry model-supplied date/title into local build.
                    entries.append(SegmentEntry(startLine: start, endLine: end, date: nil, title: nil))
                }
                completion(.success(SegmentResult(entries: entries, mapping: mapping)))
            }
        }
    }

    private static func parseMapping(_ rawMapping: [String: Any], confidenceJSON json: [String: Any]) -> Mapping {
        let pick = { (key: String) -> String? in
            guard let value = rawMapping[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        var confidence = (json["confidence"] as? NSNumber)?.doubleValue ?? 0.5
        if !confidence.isFinite { confidence = 0.5 }
        confidence = max(0, min(1, confidence))
        return Mapping(
            dateField: pick("dateField"),
            titleField: pick("titleField"),
            bodyField: pick("bodyField"),
            tagsField: pick("tagsField"),
            locationField: pick("locationField"),
            confidence: confidence)
    }

    /// 原始请求：POST /api/import/analyze，body 含 mode（nil 时不发，即 map
    /// 模式老契约）；200 解 JSON，其余状态码按既定分流。
    private static func post(
        fileKind: String,
        mode: String?,
        structure: [String: Any],
        samples: [String],
        authorized: () -> Bool,
        completion: @escaping (Result<[String: Any], Failure>) -> Void
    ) {
        // 功能本地化续查 17：未登录／云端会话过期／未明示同意绝不发
        // 请求（调用方门控之外的兜底），按未授权回落手动对字段。
        guard authorized(), let accountId = SessionManager.shared.currentUser?.id,
              !SessionManager.shared.cloudSessionExpired,
              hasConsent(accountId: accountId) else {
            completion(.failure(.unauthorized))
            return
        }
        let body = BearyDiaryImportDesensitize.requestPayload(
            fileKind: fileKind, mode: mode, structure: structure, samples: samples)
        guard authorized() else {
            completion(.failure(.unauthorized))
            return
        }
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
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.failure(.invalidResponse))
                return
            }
            completion(.success(json))
        }
    }
}
