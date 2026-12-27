import UIKit

// ===== 评论本地化 =====
//
// 评论本体与评论图不再过服务器：记录走 profile-assets 通用同步腿
// 的评论集合（BearyProfileAssetsStore，iCloud／LAN／WebDAV 全集
// 交换、新增并集、删除墓碑恒胜），图字节存 Application Support
// 持久目录并镜像 SHA-256 媒体缓存，显示经哈希伪 URL 由图片加载器
// 拦截只读本机（未同步模糊占位、不走服务器）。游客可用（-1 桶，
// 登录后按 uuid 并集并入账号桶）；只留本机篇评论本地可写、
// 外发时滤掉（BearyProfileAssetsStore.syncSet）。
//
// 旧服务端评论迁移（只下回不清，服务端清理留切片 4）：
// - 登录 kick 扫本地已有篇目（可读快照里本人、非 localOrigin、
//   非示例、未整篇迁完的篇，每轮上限 30 篇、本进程试过不重试），
//   逐篇拉 GET /entries/:id/notes，逐条下图字节转哈希、建本地
//   记录（确定性 uuid，多设备同迁不重复）、记服务端 id -> uuid
//   映射防重复；整篇全成功才标迁完，失败保留下轮重试。
// - 本地没有的篇不在扫的范围：服务端没有批量 notes 口，为迁
//   评论枚举全部服务端篇目代价过大；这类篇日后同步到本地或在
//   详情页打开时，由详情页单篇拉取迁移补上（见
//   fetchAndMigrateEntry），不丢。
// - localOrigin 篇（游客并入／导入、只存在本机）服务端无此篇，
//   不拉；只留本机篇若曾在服务端（标记前已同步）照拉——下回是
//   入站救援，迁入后外发过滤保证其评论不再出本机。
// - 未迁完的旧评论在详情页以旧数据 fallback 显示（签名 URL），
//   迁一条少一条；失败保留 fallback、下次重试。
// 本文件只进 App target（碰 SessionManager／图片加载器）。

enum BearyCommentLocal {

    /// 当前账号桶（游客 -1，与头像／表情／日记本地桶同口径）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    /// 评论图显示 URL：哈希伪 URL，图片加载器拦截只读本机
    /// （未同步模糊占位，不拿哈希去服务器要图）。
    static func imageURL(hash: String) -> URL? {
        URL(string: "https://teddyhn.com/beary/api/images/\(hash)")
    }
}
