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
