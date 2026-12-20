# 测试登记表（恒跳过／已知抖动）

2026-12-20 专家审计 15 一般 9：恒跳过给「有覆盖」错觉，
抖动靠人重跑。本表登记 CI 恒跳过项与已知抖动，重跑前先查表；
新测禁用 sleep 等待（用轮询／expectation），恒跳过须在此登记
真机验法。计数随增删更新。

## CI 恒跳过（9 处 XCTSkip）

| 位置 | 原因 | 真机／外部验法 |
|---|---|---|
| BearyCloudKitSpikeTests ×2 | 无 iCloud 身份，单测无宿主 | 真机登录 iCloud 后手动跑探针 |
| BearyLANSyncTests Keychain ×2 | 无宿主读不到钥匙串 | 真机双机配对全流程 |
| BearyHDRGainMapTests ×1 | 模拟器无 HDR 增益图样本 | 真机 HDR 照片导入查看 |
| BearyScreenshotTests ×4 | iPad 目的地未进 workflow 等 | 截图 workflow 加 iPad 目的地后启用（workflow 改动另行） |

## 已知抖动

| 测名 | 日期 | 现象 | 处置 |
|---|---|---|---|
| （暂无登记；CI 抖一次先记这里再重跑，不无脑 rerun） | | | |

## 新测规矩

- 等待用轮询（waitFor 范式）或 expectation，不用 sleep／Thread.sleep。
- UserDefaults 用独立 suite 并在 tearDown 清，不碰 standard 存量键；
  存量 46 处 standard 引用不重写，新测不新增。
- 无断言测不许合入：只调不验的改名标 smoke 并补状态断言。
- 新功能纯逻辑抽进单测 target 补测（渠道／Plus 门／MCP 过滤
  已按此收口），界面交互冒烟走截图测试 target。
