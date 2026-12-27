import Foundation
import os

/// 诊断日志唯一入口（2026-11-22 Li 定）：全仓诊断日志只走这里。
///
/// 此前每处手写 `"[标签] ..."` 前缀（61 处），标签各写各的、同一标签内格式
/// 也不统一；现标签与格式只剩这一处。2026-12-19 Li 定 Release 日志脱敏：
/// 改走系统 Logger，标签是固定串可公开，消息整段标 private——调用方拼进
/// 消息的账号／条目标识在统一日志里一律脱敏，不落明文；诊断事件本身保留
/// （notice 级落盘，Console／sysdiagnose 仍能看到标签与事件存在）。
/// print 临时调试输出不在本次收口范围，另行分清删留。
enum BearyLog {
    private static let logger = Logger(subsystem: "com.teddyhn.beary", category: "diagnostics")

    /// 已拼好的消息（插值串）：标签公开、消息脱敏记一行。
    static func debug(tag: String, message: String) {
        logger.notice("[\(tag, privacy: .public)] \(message, privacy: .private)")
    }

    /// NSLog 风格格式串＋参数：先拼串再记一行，避免消息里的 `%` 被当成格式符；
    /// 拼好的整段同走 private 脱敏。
    static func debug(tag: String, _ format: String, _ args: CVarArg...) {
        let message = String(format: format, arguments: args)
        logger.notice("[\(tag, privacy: .public)] \(message, privacy: .private)")
    }
}

/// 性能测量尺子（专家审计第二轮第 2 组，18 主要 1）：signpost
/// 唯一入口。只记固定区间名，不带账号/条目/正文任何标识，规模
/// 也不带；Instruments 里按 subsystem 过滤即可分腿量时。区间名
/// 全部登记在 Name 表里，调用点只准用常量、不准写裸字符串，
/// 新增热点先在此登记再埋点（契约脚本
/// scripts/test-signpost-registry-contract.py 对账）。
enum BearyPerf {
    private static let signposter = OSSignposter(
        subsystem: "com.teddyhn.beary", category: "performance")

    /// 区间名登记表：拼写由编译器兜底，改名只改这一处。
    enum Name {
        // 同步 / 搜索 / 导出（既有 8 个，名字不变）
        static let syncPull: StaticString = "sync.pull"
        static let syncAttachmentExcluded: StaticString = "sync.attachment.excluded"
        static let syncAttachmentApply: StaticString = "sync.attachment.apply"
        static let syncAttachmentMissing: StaticString = "sync.attachment.missing"
        static let syncLanFetchAttachmentLookup: StaticString = "sync.lan.fetchAttachment.lookup"
        static let searchIndexRebuild: StaticString = "search.index.rebuild"
        static let exportMarkdownCollect: StaticString = "export.markdown.collect"
        static let exportMarkdownFinish: StaticString = "export.markdown.finish"
        // 冷启 / 首屏
        static let launchColdStart: StaticString = "launch.coldStart"
        static let launchFirstScreenAssembly: StaticString = "launch.firstScreen.assembly"
        static let launchSingleBucketMigration: StaticString = "launch.singleBucketMigration"
        // 首页 / 回顾装配
        static let homeSectionsBuild: StaticString = "home.sections.build"
        static let reviewReload: StaticString = "review.reload"
        // 编辑器
        static let editorOpen: StaticString = "editor.open"
        static let editorSave: StaticString = "editor.save"
        // 图片解码 / 导入 / 备份 / 年度报告
        static let imageDecode: StaticString = "image.decode"
        static let importParse: StaticString = "import.parse"
        static let backupExport: StaticString = "backup.export"
        static let annualReportAggregate: StaticString = "annualReport.aggregate"
    }

    /// 区间句柄：begin 后必须 end（defer 里调，失败/取消路径同样收尾）。
    struct Interval {
        fileprivate let state: OSSignpostIntervalState
        fileprivate let name: StaticString
    }

    static func begin(_ name: StaticString) -> Interval {
        Interval(state: signposter.beginInterval(name), name: name)
    }

    static func end(_ interval: Interval) {
        signposter.endInterval(interval.name, interval.state)
    }

    /// 同步块计时：返回值透传，抛错也收尾。
    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let interval = begin(name)
        defer { end(interval) }
        return try body()
    }

    // 冷启区间跨对象（SceneDelegate 起、首屏显示收），句柄寄存在
    // 这里；进程内只跑一次，暖重连/第二场景不重开，收尾幂等，
    // 场景先断开时由 disconnect 路径收掉，不留悬空区间。
    private static let coldLaunchLock = NSLock()
    private static var coldLaunchInterval: Interval?
    private static var coldLaunchFinished = false

    static func beginColdLaunch() {
        coldLaunchLock.lock()
        defer { coldLaunchLock.unlock() }
        guard !coldLaunchFinished, coldLaunchInterval == nil else { return }
        coldLaunchInterval = begin(Name.launchColdStart)
    }

    static func endColdLaunch() {
        coldLaunchLock.lock()
        let interval = coldLaunchInterval
        coldLaunchInterval = nil
        coldLaunchFinished = true
        coldLaunchLock.unlock()
        if let interval { end(interval) }
    }
}
