import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // 第三轮审计 ④：注册 BGAppRefreshTask 后台刷新（此前全仓 0 命中，
        // 系统从不会在后台唤醒 App）；标识须在 Info.plist 的
        // BGTaskSchedulerPermittedIdentifiers 里，否则注册返回 false。
        BearyBackgroundRefresh.registerAndSchedule()
        // 服务端回包叠本地锁态：BearyAPIDiary 在测试 target 里不能直引
        // BearyDiaryLock，启动时注入钩子（见 BearyAPIDiary.localLockOverlay）。
        BearyAPI.localLockOverlay = { BearyDiaryLock.overlayLocalLockState($0) }
        BearyAPI.localLockOverlayEntries = { BearyDiaryLock.overlayLocalLockState($0) }
        // LAN piece 2：注册手动 LAN 同步的 BGContinuedProcessingTask
        // （probe：须真机验证，见 BearyLANBackgroundSync 头注释）与
        // 云端收尾后的 lan -> cloud 调和钩子。
        BearyLANBackgroundSync.register()
        BearyLANReconciler.register()
        // 审计动效组：启动时后台预热全部 11 音，首次播放不走主线程文件 IO。
        // 第三轮审计 14：音效关闭时不预热（门控在 BearySoundPlayer.prewarmAll 内）。
        BearySoundPlayer.prewarmAll()
        // 审计四轮 16：启动时清掉过期导出临时文件（只认 teddyhn-data-
        // 前缀、只清超过 24 小时的，中途退出残留兜底；分享收起即删仍是主路径）。
        BearySettingsViewController.BearyExportTempFileCleanup.cleanStaleExportFiles()
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration",
                                          sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}
