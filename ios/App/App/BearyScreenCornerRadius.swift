import UIKit

// ===== 屏幕圆角：按机型查表（Li 2026-12-08 定：所有弹窗圆角跟手机屏幕圆角一致，
// 推翻 2026-11-30 Threads 38pt 定版）=====
// iOS 没有公开 API 直接读屏幕角（_displayCornerRadius 是私有 API，不能上架用），
// 故按 utsname machine 查表。实测值来自 _displayCornerRadius 汇总，
// ScreenCorners 包与 iospharo device-geometry 两处独立来源逐值一致。
// 17 系在表中无实测值：17 Pro 取 Li 2026-11-27 实测 62pt；17 Pro Max／17 与
// 16 Pro Max／16 Pro 同尺寸屏幕，同取 62；Air 与 17e 按同尺寸面板推断
// （62／47.33），待真机核实。查不到的机型（新机／模拟器）回落 38pt（旧定版值）。

enum BearyScreenCornerRadius {

    /// 当前设备的屏幕圆角（pt）。底 sheet 与居中卡片一律取此值。
    static var current: CGFloat {
        radius(for: machineIdentifier())
    }

    private static func machineIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        return mirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
    }

    private static func radius(for machine: String) -> CGFloat {
        if machine.hasPrefix("iPad") {
            return 18
        }
        switch machine {
        // X / XS / XS Max / 11 Pro / 11 Pro Max：39
        case "iPhone10,3", "iPhone10,6", "iPhone11,2", "iPhone11,4", "iPhone11,6", "iPhone12,3", "iPhone12,5":
            return 39
        // XR / 11：41.5
        case "iPhone11,8", "iPhone12,1":
            return 41.5
        // 12 mini / 13 mini：44
        case "iPhone13,1", "iPhone14,4":
            return 44
        // 12 / 12 Pro / 13 / 13 Pro / 14 / 16e / 17e：47.33
        case "iPhone13,2", "iPhone13,3", "iPhone14,2", "iPhone14,5", "iPhone14,7", "iPhone17,5", "iPhone18,5":
            return 47.33
        // 12 Pro Max / 13 Pro Max / 14 Plus：53.33
        case "iPhone13,4", "iPhone14,3", "iPhone14,8":
            return 53.33
        // 14 Pro / 14 Pro Max / 15 全系 / 16 / 16 Plus：55
        case "iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone15,5", "iPhone16,1", "iPhone16,2", "iPhone17,3", "iPhone17,4":
            return 55
        // 16 Pro / 16 Pro Max / 17 Pro / 17 Pro Max / 17 / Air：62
        case "iPhone17,1", "iPhone17,2", "iPhone18,1", "iPhone18,2", "iPhone18,3", "iPhone18,4":
            return 62
        // SE 2 / SE 3：方角 0
        case "iPhone12,8", "iPhone14,6":
            return 0
        default:
            return 38
        }
    }
}
