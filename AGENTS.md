# Beary iOS｜仓库地图

Swift + UIKit 为主，主 App 最低 iOS 17。下列路径从仓根算起。
这里维护客户端；服务器实现、线上变更与 App 发版是不同任务。

## 先定位需求
每次新需求、修订或子任务，先读 [仓内方法与验收清单](docs/agent-workflow.md)。
- 从真实入口跟到数据来源，读最后确认的规格和后续修订。
- 设计、实现和委派前，先按 ui-walkthrough 走一遍用户操作：
  正常结果是什么？还有哪种合理用法或中断需要保留？
- 再按 ponytail 选最小完整改法：复用哪个入口，哪些行为保持不变？
- 由执行者自己写出三项具体验收结果，按结果复核，回执只记录步骤。
- 原生对稿按相同状态比画面，转场另看过程和中断；编译与实机结果分列。

## 目录导航
以下文件名相对 ios/App/App/。
- 场景和导航：SceneDelegate.swift、BearyChromePages.swift
- 今日纸张：BearyToday.swift
- 日记列表：BearyTimelineTableView.swift；与今日共用 BearyTimelineCell.swift
- 详情和共享转场：BearyDetailViewController*.swift
- 编辑器：BearyComposer*.swift；贴纸和轮廓绕排：BearyStickers.swift
- 回顾：BearyReview*.swift；个人页：BearyProfileViewController*.swift
- 设置与子页：BearySettings*.swift
- 字号与公共样式：BearyDynamicType.swift、BearyNativeDesign.swift
- 日记存储与草稿：BearyEntrySyncStore.swift、BearyDraftStore*.swift
- 附件：BearyDiaryAttachments.swift；同步选择：BearySyncRouting.swift
- WebDAV：BearyWebDAV.swift；备份恢复：BearyBackup.swift
- 导出：BearyPDFEngine.swift、BearyMarkdownExport.swift
- 身份与权益：SessionManager.swift、BearyPlusGate.swift、BearyRevenueCat.swift（旧会话保留；本机身份不要求 Beary 登录）
- 年龄段：BearyAgeAssurance.swift、BearyDeclaredAgeAdapter.swift
- MCP：BearyMCPInboxSync.swift（旧会话队列）、BearyMCPDeviceConnection.swift（TestFlight 设备登记）
- 工程及目标归属：ios/App/App.xcodeproj/project.pbxproj（仓根路径）

## 按需阅读（仓根路径）
- 定稿还原：.agents/skills/beary-design-parity/SKILL.md
- 本地优先与联网例外：docs/local-first.md
- 数据结构：docs/cloudkit/SCHEMA.md、docs/cloudkit/schema.ckdb
- 本地化：以目标对应的 xcstrings 为准；docs/i18n-plan.md 仅参考键与格式约定。
- 已知跳过与设备要求：docs/testing-register.md
- 外部接口兼容与回滚：docs/operations/release-rollback.md
- PR 入口：.github/workflows/ios.yml；手动构建：.depot/workflows/ios.yml

## 命令地图（仅在任务授权范围内使用）
从仓根执行；下面按任务选用，不是每次都跑的清单。
接入前置钩子时用 Node 18+，TURN、CODE 和三段答案换为本轮实际值。
未接入时按开头三个问题人工核对；纯只读进度问答无需回执。

    node scripts/beary-preflight.cjs read TURN
    node scripts/beary-preflight.cjs confirm TURN CODE "入口与用户目标" "另一种用法或中断" "最小改法和保留项"

三段占位词只作格式解释，必须填写本轮实际结果。

PR 检查（前两项按增量）：BASE_SHA 预先设为本次 PR 的实际基线提交。

    bash tools/beary-lint.sh --base "$BASE_SHA"
    python3 scripts/check-i18n-hardcoded.py --base "$BASE_SHA"
    python3 scripts/check-usage-descriptions.py
    python3 scripts/check-beary-page-wiring.py

授权编译时，在装有 Xcode 和对应 SDK 的 Mac 上使用：

    xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

## 架构边界
1. 日记与附件由本地存储负责，联网只走登记的同步与授权路径；私密内容不属于会员服务。
2. 按真实归属和解锁状态决定可见内容；列表、缓存和导出也可能泄露隐私。
3. 保留工具的权限与信任检查。预检不授予测试、联网、提交或发布权限。
