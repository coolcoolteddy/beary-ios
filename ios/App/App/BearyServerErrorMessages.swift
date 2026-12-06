import Foundation

/// 服务端业务码→用户文案共享码表：发布与编辑共用的四个分支。
/// BearyPublishCenter.message(forPublishError:) 与
/// BearyComposerViewController.message(forUpdateError:) 先查这里，
/// 未命中再走各自专属分支与默认文案；文案一字不改。
enum BearyServerErrorMessages {
    /// 共用分支命中时返回文案，未命中返回 nil。
    static func sharedMessage(forServerCode code: String) -> String? {
        switch code {
        case "content too long":
            return NSLocalizedString("server_error.content_too_long", comment: "")
        case "title too long":
            return NSLocalizedString("server_error.title_too_long", comment: "")
        case "image unavailable":
            return NSLocalizedString("server_error.image_unavailable", comment: "")
        case "storage_quota_exceeded":
            // 存储已满（服务端 413）：上传被拦、重试必败，调用方须弹
            // 提示、不静默；文案为 Li 定版（2026-12-06 内测期口径）。
            return NSLocalizedString("server_error.storage_quota_exceeded", comment: "")
        default:
            return nil
        }
    }
}
