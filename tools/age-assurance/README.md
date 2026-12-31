# 年龄段验证交接

接入基线 4fb00d88。生产工厂返回 nil。保留 iOS 17，工程没有开启任何 DAR 编译条件、签名或权限。当前启动路径不依赖旧引导或登录。SceneDelegate 在前台路由结束后复查实际窗口、启动遮罩、键盘、转场和弹窗，BearyAppLockScene 在锁屏和解锁淡出期间拒绝展示。身份世代仅撤销旧票据。清除准备、撤回、删除和失活后须检查旧结果失效。长时间弹窗可能错过本轮检查。每进程最多一次 SDK 查询链，重启后无跨进程去重。

## Mac 离线检查

在干净的同一提交、已安装 SDK 和运行时的断网 Mac 上从仓库根运行。记录 HEAD、Xcode、SDK 版本和各自输出的临时目录。用实际安装的运行时标识替换示例，缺失则保留 HOLD，不下载。

    xcrun simctl list runtimes available
    bash tools/age-assurance/verify-mac.sh com.apple.CoreSimulator.SimRuntime.iOS-17-5
    bash tools/age-assurance/verify-mac.sh com.apple.CoreSimulator.SimRuntime.iOS-27-3

脚本在设备和模拟器 SDK 上检查 UIKit 请求 26.0、资格 26.2、监管标记 26.4 的签名及低版本诊断，并以 iOS 17 部署目标检查默认和 SDK_CHECK 分支。独立 Swift 包仅复制本地源码，创建并清理专用模拟器。每轮要求 18 项协调器测试、1 项真实锁管理器合成窗口测试和 1 项工厂关闭测试全部通过。保留 tests.xcresult 和 tests.json。既不启动主 App，也不调用 Apple 服务。另在已有完整离线依赖缓存时只构建宿主，确认 SceneDelegate 和项目成员关系。

    xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug -destination 'generic/platform=iOS Simulator' -disableAutomaticPackageResolution -skipPackageUpdates CODE_SIGNING_ALLOWED=NO build
    bash tools/age-assurance/verify-mac.sh --release-offline /absolute/path/to/SourcePackages

Release 入口仅在物理断网或已隔离外网的 Mac 手动运行。传入与此提交匹配的已预热 SourcePackages 路径，脚本复制到新临时目录，限制子进程外联，禁用自动解析、更新和签名。检查真实 App 的 Release 设置、Swift 输入清单和设备产物链接，不安装或启动。缺少锁文件、缓存、沙盒工具或构建失败时保持 HOLD，不回退联网。设置和日志仅保留在本机。

## Apple 沙盒单独验收，当前未授权执行

[Apple 年龄保障](https://developer.apple.com/support/age-assurance/) 的加州自动分享说明针对 2027 年 1 月 1 日起新建 Apple 账户和 27.3+。使用最新可用 SDK 复核，建议至少 26.5。资格和监管要求不证明具体地区、建号日期或法律适用性。不得按 IP、位置或 Beary 身份猜测。[请求说明](https://developer.apple.com/documentation/declaredagerange/requesting-people-share-their-age-range-with-your-app) 允许系统调整边界，任何非精确组合均为未知。

1. 仅在另获授权、有隔离测试设备及专用 Apple Sandbox 测试身份时继续。由负责人核对开发团队资格、独立实验目标的开发描述文件和实际签名均允许 [com.apple.developer.declared-age-range](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.declared-age-range) 布尔真。可在 Mac 本地用 codesign --verify --strict 和 codesign -d --entitlements :- 检查实验 App。不要传回标识、凭证或描述文件。未确认沙盒环境则停止，包名和开关本身无法证明环境。
2. 使用独立空白 UIKit 开发目标，部署 27.3+，包名以 .AgeLab 结尾。仅加入 BearyAgeAssurance.swift、BearyDeclaredAgeAdapter.swift 和 SandboxCheck.swift。设置 DEBUG、DAR_LAB、BEARY_DAR_SDK_CHECK 和 Info.plist 布尔 DARIsolatedSandbox。不要改 Beary 项目。根控制器持有一个 SandboxCheck，失活时调用 invalidate()，仅手动按钮执行 await check.compare(in: self, expected: .under13)。每轮重启，替换预期枚举。仅在内存查看布尔结果。
3. 按 [Apple 沙盒指南](https://developer.apple.com/documentation/storekit/testing-age-assurance-in-sandbox) 逐一设置四组合成范围。上限 12 对应 under13，13–15 对应 from13To15，16–17 对应 from16To17，下限 18 对应 atLeast18。期望 true，false 表示不匹配。拒绝、取消、失活、不可用或意外范围应返回 nil，不能算作四档通过。实验入口直接测请求，不证明生产资格判断、实际加州人群或法律合规。
4. 独审后另行验收宿主锁屏、解锁动画、键盘、弹窗、换窗、失活、清除与撤回、离线记日记。仅注入合成服务，不连真实账户。确认不新增权限提示、不落盘、不出现在日志、同步、备份、购买、MCP 或账户数据中。生产启用、刷新频率、7 月 1 日存量范围及监护人规则须由负责人和法律顾问另审。

## 文案仅供单独评审

发布前核对 BearyLegalTexts.swift 与其他发布载体。仅在未来实际启用后替换各段最后一句，保持原 14 岁监护人政策。13–15 档无法判断是否已满 14 岁或证明监护人同意。

- 在适用情况下，本应用可能通过 Apple 请求年龄段，不收集出生日期或身份证件。年龄段不能证明监护人同意。
- Where applicable, the App may request an age range through Apple. It does not collect your date of birth or identity documents. An age range does not establish guardian consent.
