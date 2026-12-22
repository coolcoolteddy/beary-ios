// 图片资源名常量入口：资源改名时只改这里，调用点不用逐处改。
// 只收多处共用的名字；一次性名字与动态名（"emote_\(key)"）仍就地写，不单列。
// 本文件刻意不依赖 UIKit，只用 String，以便以后进测试 target 也不用改。

enum BearyAssets {
    /// 横版官方 logo（BearyAppLock／Feed／ID 卡／登录／SceneDelegate 共 7 处）。
    /// 圣诞节日期间（12 月 1–25 日，开发者节日期间开关可强制）自动换
    /// 戴帽版，过后自动摘；帽版画布更高（620×272，熊字同比例、帽子
    /// 上溢），定框调用点须按图宽高比给高（顶栏/AppLock 已做，N24），
    /// 不得把帽版塞回普通版 79×28 定框压小。
    /// 年报小熊裁切直用 "LogoHorizontal" 原图（裁切坐标按原图），不走这里。
    static var logoHorizontal: String {
        BearyChristmasHat.isChristmasPeriod ? "LogoHorizontalChristmas" : "LogoHorizontal"
    }
    /// 皇冠图（BearyCrownView／原图上传 sheet 共 2 处）。
    static let crown = "crown"
}
