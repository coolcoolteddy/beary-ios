import Foundation

/// 服务端业务码→用户文案共享码表：发布与编辑共用的分支。
/// 标题/正文不限字数（定版），旧 title/content too long 码不再映射
/// 过期字数文案，落调用方默认失败句。
/// BearyPublishCenter.message(forPublishError:) 与
/// BearyComposerViewController.message(forUpdateError:) 先查这里，
/// 未命中再走各自专属分支与默认文案；文案一字不改。
enum BearyServerErrorMessages {
    /// 共用分支命中时返回文案，未命中返回 nil。
    static func sharedMessage(forServerCode code: String) -> String? {
        switch code {
        case "image unavailable":
            return NSLocalizedString("server_error.image_unavailable", comment: "")
        default:
            return nil
        }
    }
}
