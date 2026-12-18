import UIKit

/// 皇冠静态图入口：Plus 价格卡（20pt）与大标题文案内嵌附件共用。
/// 动态皇冠（卡片作者行／个人页名字旁）已随社交砍除下线，动画类与
/// Lottie 资产一并删除（2026-12-19 旧代码清理）；此处只留静态图。
/// 原图渲染不染色（tint 会吃掉橙宝石色），不走 alwaysTemplate。
enum BearyCrownView {

    /// 静态皇冠图（Plus 价格卡用）：crown.imageset 原图，
    /// 装饰性不单独停靠读屏；尺寸由调用方约束。
    static func makeStaticImageView() -> UIImageView {
        let imageView = UIImageView(image: UIImage(named: BearyAssets.crown))
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = false
        return imageView
    }

    /// 文案内嵌皇冠附件（Plus 大标题用）：原图，附件下沉约 1/8 高贴字高中心。
    /// 资产缺失回 nil，调用方保留原文不留空位。
    static func makeTextAttachment(size: CGFloat) -> NSTextAttachment? {
        guard let image = UIImage(named: BearyAssets.crown) else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -size / 8, width: size, height: size)
        return attachment
    }
}
