# CI 调度规矩（2026-12-23 定）

背景：macOS runner 并发上限 5 台，2026-12-23 极端一次等 88.5 分钟才拿到机器；
当天 9 次全量截图 7 次被取消、占约 318 分钟。先砍无效运行次数，再优化单轮秒数。
不降低测试要求：完整编译 + 单测照跑，截图全量每晚照跑。

## 8 项

1. **草稿 PR 不占 Mac。** 专家写代码/自审期间开 Draft PR，只跑 Linux 的
   style-lint / i18n-guard；标记 Ready for review 后才跑 build-test。
   转回草稿会顶掉在跑的 Mac run（concurrency）。
2. **批量集成。** 4–8 支同主题 PR 一批，堆叠拼链、只推批尾测最终集成树，
   按 squash 规则逐支落地，核对 tree SHA 全等；批末只验一次 main，
   不让每支为更新 base 反复重跑。（合入循环已按此跑，本条是成文口径。）
3. **合入优先。** 调度顺序：main 验证 > 批尾预跑 > 单支 PR > 按页截图 >
   全量截图。GitHub hosted runner 不能保证优先级，靠控制提交数量：
   繁忙时不启动全量截图；纯文档（`**.md`、`docs/**`）改动不触发 Mac。
   纯文档 PR 无 CI run 属正常，合入时不按「没绿」卡。
4. **截图按页。** 改 Paywall 只跑 Paywall 的 XCTest：手动触发 screenshots
   workflow 时填 `tests`（逗号分隔方法名，如 `test00PaywallA,test00PaywallB`）。
   非 main 分支手动全量会被 workflow 直接拒绝；全量只剩每晚 22:30 定时
   与 main 手动。同一预览分支先稳定设计再跑，别刚启动又推新代码反复取消。
5. **取消无效重跑。** 同一 SHA 已有在跑或成功的 CI 就复用结果，不手动重启；
   新提交稳定后才触发下一次。容量取消（排队久、0 步、未被 runner 接单）
   才单 job 重跑一次；真红先修。动手前先跑 `python3 tools/ci-status.py`。
6. **缓存滚动。** DerivedData（约 1.6GB）与 SwiftPM（约 559MB）key 带
   Xcode 工具链版本 + 工程结构哈希；PR 与 main push 只 restore 不 save，
   只在每晚 schedule / 手动 dispatch 由 main 滚动写新一份（key 后缀 run_id），
   restore-keys 取最新。先 A/B 一周：看 PR build-test 时长与缓存命中，
   净收益为负就回退固定 key。
7. **精简编译链。** build-test 合并为一次
   `xcodebuild -scheme App -only-testing:BearyCoreTests test`，
   不再 App build 与 BearyCoreTests test 两次包解析。npm ci 约 2 秒不动。
   以本支 PR CI 与改前单轮约 8 分钟对比，慢了回退两段式。
8. **产物按需。** 普通 PR 不上传模拟器 App，只在 main push 留 3 天；
   PR 失败只上传 xcresult 诊断（7 天）。截图成功只留截图，
   xcresult 只在失败时上传。sideload IPA 保留 14 天。

## 优先级

1 → 2 → 4 → 6 先落地（砍运行次数），其余随支带上。
与其单轮 9 分钟变 7 分钟，不如先避免排队 40 分钟。
