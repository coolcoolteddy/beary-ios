# Beary CloudKit Schema 清单

容器 `iCloud.com.teddyhn.beary`，私有数据库，自定义 zone `BearySync`。
历史依据：当时 main 的 `ios/App/App/BearyCloudKitMapping.swift`（下称 Mapping）与
`ios/App/App/BearyCloudKitSync.swift`（下称 Sync），2026-12-18 经 gh api 读取核对。
导入文件：同目录 `schema.ckdb`（先导入 Development，再在 Dashboard 部署到 Production）。
2026-12-20 专家审计 22 N4：本清单与 schema.ckdb 入仓（docs/cloudkit/），
生产部署后在此登记日期／变更／回读验证，仓外副本不再作事实源。

当前核对（2027-01-02）：按仓内 `schema.ckdb` 实数统计，当前 12 类型、137 字段。下列表格中 Mapping／Sync 数字行号为 2026-12 历史快照索引，不是现行行号；现行按各节新增符号定位。

## 2027-01-01 配乐元数据

项目负责人确认 Development 与 Production 原均无此字段。本次唯一的 schema 差异为 `DiaryEntry.songMetadata`；已部署并回读两个环境：Bytes，可选，无索引。App 复用已有的日记同步范围和版本判断，不传音频，不新增权限。本记录只说明字段就绪，不代表设备同步已验收。

## 通用口径

- `encPayload BYTES`：12 个类型都有。Mapping 的 `encryptedPayloadField` 定义字段名，`writeFields`
  新写一律逐字段明文并清 encPayload（2026-12-23 云端 E2E 已去）；encPayload 只供
  存量旧密文双读＋一次性迁移重写为明文，不再有新密文写入。明文字段与 encPayload
  都必须建（旧记录解密迁移靠 encPayload 在位）。
- `writeFields` 处理 String / [String] / NSNumber / Int64 / Double，
  经它写的字段类型由此定；身份/时间戳在各 `record(for:)` 等函数直接赋值；`songMetadata` 由 Sync 单独 JSON 编码为 Data 写入已核对的主记录副本。
- 机器对账：`scripts/check-cloudkit-schema.py` 解析 schema.ckdb 字段集，与
  Mapping/Sync 写面字段字面量逐类型对账（image/live 索引展开上限 12，动态字段
  allowlist 见脚本头），代码写了 ckdb 没有的字段即红；经 tools/beary-lint.sh
  链式调用进 CI，不再只靠人工规矩。
- 索引：**无**。代码不直接 CKQuery，读走 CKSyncEngine zone 变更 + 内存镜像
  （Sync 使用 CKSyncEngine 变更），
  故不加 QUERYABLE/SORTABLE/SEARCHABLE。系统字段（___recordID 等）隐式存在，不写。
- 权限：不写 GRANT。GRANT 只管 PUBLIC 数据库；Beary 只用私有库，
  照官方示例加 `GRANT READ TO "_world"` 反而会把类型暴露到公共库。
- 测试里的 `imageAsset`（BearyCloudKitSpikeTests）是探针、生产代码不写，不建。

## DiaryEntry（65 字段）

现行定位：Mapping `writeEntryFields`、`songVersion`（版本化 songMetadata 解码）；Sync `attachAssets`（媒体），`cloudSongs` 及对应 songMetadata 写入与回读逻辑。

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:225 |
| createdAt / updatedAt | INT64 | Mapping:226-228，Int64(毫秒) |
| content / title / weather | STRING | Mapping:232-235 |
| tags | LIST<STRING> | Mapping:234，[String] |
| temperatureC | INT64 | Mapping:236，Int64(...) |
| locationName / locationDistrict | STRING | Mapping:237-238 |
| locationLatitude / locationLongitude | DOUBLE | Mapping:239-240，Double 直写 |
| locationCountry / locationRegion / locationCity / locationStreet | STRING | Mapping:241-244 |
| quoteId / tzName | STRING | Mapping:245-246 |
| images | LIST<STRING> | Mapping:248，[String] keys |
| imageDims / liveVideos | STRING | Mapping:249-254，JSON 字符串 |
| videoKey / videoPosterHash | STRING | Mapping:255-258 |
| videoDuration | INT64 | Mapping:259 |
| voiceKey / voiceFileExtension | STRING | Mapping:260、262 |
| voiceDuration | INT64 | Mapping:261 |
| archived / archivedAt / faceLocked / faceLockedAt / originalPending | INT64 | Mapping:264-269 |
| pinned / pinnedAt | INT64 | 2026-12-22 补，置顶随篇同步 |
| emotes / transcriptText | STRING | 2026-12-22 补，EmoteCount JSON／语音转录 |
| songMetadata | BYTES | 可选、无索引，JSON 编码 BearyDiarySongSync。缺字段不改变本地记录；明确取消用带版本的 null song。 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |
| image0…image11 | ASSET | Sync:2040 清理 0..<12、2052 挂 CKAsset |
| live0…live11 | ASSET | Sync:2041、2052 |
| video0 / poster0 / voice0 | ASSET | Sync:2043-2045、2052 |

`attachAssets` 挂接与清理都封顶 12（清理 0..<12、挂接 prefix(12)），
第 13 张起走 EntryAttachment 独立记录，不写 image12+；上限由
check-cloudkit-schema.py 展开 image0…11/live0…11 对账并拦超限绑定。

## Draft（9 字段）

现行定位：Mapping `record(forDraft:)`、`record(forDraftRecord:)`、`update(_:withDraftRecord:)`。

| 字段 | 类型 | 依据 |
|---|---|---|
| draftId | STRING | Mapping:345 |
| updatedAt | INT64 | Mapping:346，updatedAtMs |
| deleted | INT64 | 普通草稿记录初建为 0，`update(_:withDraftRecord:)` 可写删除墓碑 |
| content / payload / title | STRING | payload 为 JSON 字符串 |
| mediaHashes | LIST<STRING> | 2026-12-22 补，明文身份供引擎判定挂接 |
| mediaAssets | LIST<ASSET> | 2026-12-22 补，与 mediaHashes 平行列表同序同长 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## DiaryBook（12 字段，含 2026-12-20 补封面四字段）

现行定位：Mapping `record(for:)`（BearyDiaryBook）、`record(forBookRecord:)`、`update(_:withBookRecord:)`；Sync `attachCoverAsset`。

| 字段 | 类型 | 依据 |
|---|---|---|
| bookId | STRING | Mapping:380 |
| updatedAt | INT64 | Mapping:381 |
| deleted | INT64 | 普通本记录初建为 0，`update(_:withBookRecord:)` 可写删除墓碑 |
| name / coverTheme / coverFont | STRING | Mapping:386-390 |
| sortOrder | INT64 | Mapping:388，Int64(book.sortOrder) |
| coverImageKey / coverColorHex / coverHash | STRING | 2026-12-20 补封面字段 |
| coverAsset | ASSET | 2026-12-20 补，Sync attachCoverAsset 挂接 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## BookAssignment（5 字段）

现行定位：Mapping `record(forAssignmentRecord:)`、`update(_:withAssignmentRecord:)`、`record(forAssignment:)`。

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:418 |
| updatedAt | INT64 | Mapping:419 |
| deleted | INT64 | Mapping:420、422（身份与整包各写一份，同字段） |
| bookId | STRING | Mapping:423，解绑时省略 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## Setting（4 字段，历史兼容定义）

现行设备偏好保存在本机；`BearySettingsSync` 版本记录仅用于明确的全量备份和恢复。原协议键名、Mapping 的字段定义及兼容解析继续保留（`BearySettingsSyncMerge.swift`），不能据此认为仍同步设置。schema 继续保留，不改名、不删字段。下表为历史字段依据。现行定位：Mapping `record(for:)`（BearySettingsSyncEntry）、`setting(from:)`；Sync `isDevicePreference`、`enqueueSave`、`handleAuthorizedEvent`。普通 Setting 在保存和下载路径被过滤；仅历史 `__e2e__` 协议标记可读并在旧加密迁移中清理，不是偏好同步例外。

| 字段 | 类型 | 依据 |
|---|---|---|
| key | STRING | Mapping:448 |
| updatedAtMs | INT64 | Mapping:449 |
| value | STRING | Mapping:450，读侧 string() Mapping:466 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## Bookmark（4 字段）

现行定位：Mapping `record(forBookmark:)`、`update(_:with:)`（BearyBookmarkSyncRecord）。

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:481 |
| bookmarkedAt | INT64 | 经 writeFields 明文写 |
| deleted | INT64 | Mapping:483，Int64(bookmark.deleted) |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## TrashEntry（4 字段）

现行定位：Mapping `record(forTrash:)`、`update(_:withTrash:)`。

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:521 |
| deletedAt | INT64 | Mapping:522，Int64(item.deletedAt ?? 0) |
| payload | STRING | Mapping:523，TrashItem JSON 字符串 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## ProfileAssets（9 字段，现行评论同步与历史兼容字段）

现行 `BearyEntrySyncProfileAssets` 及 `BearyCloudKitSync.pushThenPullProfileAssets` 采用 `diaryOnly`，只同步符合日记准入规则的评论及评论图，回填也只处理评论。头像、昵称均在本机处理（`BearyEditProfileViewControllerSave.swift`），不随日记同步；`replaceComments` 保留旧 payload 中头像及未知字段，不写新头像 CKAsset。新记录仍可能含空头像结构/零版本作为旧协议兼容字段；已有旧头像字段并非当前头像同步，不能据此清除旧副本或迁移历史数据。自定义表情已退役，现行评论挂接路径清理旧 `emojiHashes`/`emojiAssets`。下表仍保留已建字段的历史定义、字段类型及当时依据，不代表现行写面。

| 字段 | 类型 | 依据 |
|---|---|---|
| payload | STRING | Mapping:562，全集 JSON 字符串 |
| avatarHash | STRING | Mapping:564 |
| avatarUpdatedAt | INT64 | 历史兼容字段；Mapping `record(forProfileAssets:)` 直接赋值，`plaintextIdentityFields` 允许旧身份字段读取 |
| emojiHashes / commentHashes | LIST<STRING> | Mapping:566-570，[String] |
| avatarAsset | ASSET | Sync:1549 CKAsset |
| emojiAssets / commentAssets | LIST<ASSET> | Sync:1593 [CKAsset]，与 hashes 平行列表 |
| encPayload | BYTES | Mapping:45，旧密文双读迁移 |

## 自检

- 当前 12 个 schema 类型：Mapping `RecordType` 保留其中 11 个定义（含 Setting 历史兼容，不再常规同步）；额外 PastSelfMessage 已退役，仅保留 schema 定义并按旧记录清理规则处理。不把 schema 存在当作当前功能开放。
- 每类型含 encPayload BYTES（旧密文双读迁移）；无重复字段。
  写面字段 ⊆ ckdb 字段集由 scripts/check-cloudkit-schema.py 机器对账。
- ckdb 语法对照 Apple 官方《Integrating a Text-Based Schema into Your Workflow》grammar：
  DEFINE SCHEMA + RECORD TYPE name ( field TYPE, ... ); 列表型 LIST<STRING>/LIST<ASSET>，
  注释 //。与官方示例的差别只有两处且有意：不写系统字段（官方说隐式存在、非必需）、
  不写 GRANT（私有库，见上）。
- 字段总数 137：DiaryEntry 65、Draft 9、DiaryBook 12、BookAssignment 5、Setting 4、
  Bookmark 4、TrashEntry 4、ProfileAssets 9、EntryPurge 4、EntryAttachment 11、
  PastSelfMessage 5、DiaryTemplate 5（以 schema.ckdb 实数为准）。

## 2026-12-20 新增（专家严重2/3 同批，2026-12-20 09:48 已部署 Production 并回读核实 10 类型）

部署前备份：`backup-20261220/schema-before.ckdb`＋`SCHEMA-before.md`
（现行生产 8 类型/101 字段，本批不覆盖不改名，只加）。
部署后应为 10 类型/120 字段，旧类型字段逐字不变（DiaryBook 除外加四字段）。

- DiaryBook 补封面四字段（代码已写、生产缺失，带封面的本保存会被拒）：
  `coverImageKey STRING`、`coverColorHex STRING`、`coverHash STRING`
  （Mapping update/bookRecord、identity 白名单已含 coverHash）、
  `coverAsset ASSET`（Sync attachCoverAsset 挂接）。
  能同批加：纯新增字段、无改名无类型变更，旧客户端不写不读不受影响。
- EntryPurge（4 字段）：`entryId STRING`、`purgedAt INT64`（毫秒）、
  `deviceId STRING`、`encPayload BYTES`。recordName `purge-<entryId>`。
  明文身份 entryId/purgedAt，deviceId 经 writeFields 明文写（旧密文双读迁移）。
  语义：purge 恒胜离线编辑、永不清理；只留本机/本地独有篇不外发。
- EntryAttachment（11 字段）：`attachmentId STRING`、`entryId STRING`、
  `contentHash STRING`（字节 sha256 内容寻址）、`fileName STRING`、
  `storedName STRING`、`size INT64`、`mimeType STRING`、
  `updatedAt INT64`（毫秒）、`deleted INT64`（附件墓碑）、
  `asset ASSET`（字节）、`encPayload BYTES`。
  recordName `attach-<attachmentId>`。明文身份 attachmentId/entryId/
  contentHash/size/updatedAt/deleted，fileName/storedName/mimeType 明文写。

## 2026-12-21 新增（摆设审计第 3/4/9 条同步补腿，已部署 Production）

Production 现行 12 类型（2026-12-22 部署并回读核实，含退役的 PastSelfMessage）。
顺序：先导入 Development 验证、部署 Production 并回读，再发写新
字段的包；未部署时带新字段的保存被生产环境拒（日记/草稿/模板腿
失败重试，本地数据不丢，LAN 不受影响）。旧客户端不写不读新字段；
旧版写回会清掉新字段，靠本机保值（saveDay pinned/emotes）与有
字节设备补挂兜底，不丢本地。

- DiaryEntry 补四字段：`pinned INT64`、`pinnedAt INT64`（毫秒）、
  `emotes STRING`（EmoteCount JSON）、`transcriptText STRING`。
  经 writeFields 明文写同正文口径（旧密文双读迁移）。
- Draft 补两字段：`mediaHashes LIST<STRING>`（明文身份，引擎判定
  挂接）、`mediaAssets LIST<ASSET>`（平行列表同序同长）。
- DiaryTemplate（5 字段）：`templateId STRING`、`updatedAt INT64`
  （毫秒）、`deleted INT64`（删除墓碑）、`payload STRING`、
  `encPayload BYTES`。recordName `template-<templateId>`。
- PastSelfMessage：2026-12-21 已部署 Production；2026-12-22
  功能删除后退役——类型删不掉、保留定义，客户端停写停读、
  拉到存量记录即登记删除，不再有新记录。

## 部署记录

| 日期 | 变更 | 回读验证 |
|---|---|---|
| 2026-12-20 09:48 | 新增 EntryPurge／EntryAttachment 两类型、DiaryBook 补封面四字段（只加不改） | Production 10 类型回读核实 |
| 2026-12-21 | 新增 PastSelfMessage 类型（只加不改） | Production 11 类型回读核实 |
| 2026-12-22 | DiaryEntry 补 pinned/pinnedAt/emotes/transcriptText、Draft 补 mediaHashes/mediaAssets、新增 DiaryTemplate 类型 | Production 12 类型、136 字段回读核实 |
| 2026-12-22 | PastSelfMessage 退役（功能删除，类型保留） | 客户端停写停读、存量记录拉到即删 |

规矩：schema 只加不改不删（生产已部署字段改名／改类型会拒旧客户端写入）；
新字段先入本文件与 schema.ckdb、再导入 Development 验证、最后部署
Production 并回读；代码写新字段的支与 schema 部署同批，顺序是先部署
schema 再发写新字段的包。写面与 ckdb 的对账由
scripts/check-cloudkit-schema.py 经 beary-lint 链式调用机器执行，
代码先写未入 ckdb 的字段在 CI 即红，不等生产拒收。
