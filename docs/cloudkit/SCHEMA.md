# Beary CloudKit Schema 清单

容器 `iCloud.com.teddyhn.beary`，私有数据库，自定义 zone `BearySync`。
依据：main 的 `ios/App/App/BearyCloudKitMapping.swift`（下称 Mapping）与
`ios/App/App/BearyCloudKitSync.swift`（下称 Sync），2026-12-18 经 gh api 读取核对。
导入文件：同目录 `schema.ckdb`（先导入 Development，再在 Dashboard 部署到 Production）。
2026-12-20 专家审计 22 N4：本清单与 schema.ckdb 入仓（docs/cloudkit/），
生产部署后在此登记日期／变更／回读验证，仓外副本不再作事实源。

## 通用口径

- `encPayload BYTES`：8 个类型都有。Mapping:48 定义字段名，Mapping:64-94 `writeFields`
  开启加密时把敏感字段整包 JSON 加密成 `Data` 写入；未开启时逐字段明文写并清 encPayload。
  所以明文字段与 encPayload 都必须建。
- `writeFields` 明文分支只认 String / [String] / Int64 / Double 四种值（Mapping:70-82），
  经它写的字段类型由此定；身份/时间戳字段在各 `record(for:)` 里直接赋值。
- 索引：**无**。代码不直接 CKQuery，读走 CKSyncEngine zone 变更 + 内存镜像
  （Sync:16 注释明说），全仓无 NSPredicate/CKQuery/sortDescriptors 用于 CloudKit，
  故不加 QUERYABLE/SORTABLE/SEARCHABLE。系统字段（___recordID 等）隐式存在，不写。
- 权限：不写 GRANT。GRANT 只管 PUBLIC 数据库；Beary 只用私有库，
  照官方示例加 `GRANT READ TO "_world"` 反而会把类型暴露到公共库。
- 测试里的 `imageAsset`（BearyCloudKitSpikeTests）是探针、生产代码不写，不建。

## DiaryEntry（60 字段）

身份字段 Mapping:225-228；敏感字段整包 Mapping:232-269；asset 由 Sync `attachAssets` 挂（Sync:2038-2055）。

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
| encPayload | BYTES | Mapping:48、92 |
| image0…image11 | ASSET | Sync:2040 清理 0..<12、2052 挂 CKAsset |
| live0…live11 | ASSET | Sync:2041、2052 |
| video0 / poster0 / voice0 | ASSET | Sync:2043-2045、2052 |

⚠️ 风险点：`attachAssets` 按 `images.enumerated()` 挂 `image<index>`，代码里没看到 12 的上限截断，
清理只清 0..<12。若某篇 images 超过 12 张，会写出 image12+，生产 schema 没这字段会被拒。
schema 按清理口径建到 11；建议另开支给 attach 加上限（或确认图片数恒 ≤12）。

## Draft（7 字段）Mapping:338-352

| 字段 | 类型 | 依据 |
|---|---|---|
| draftId | STRING | Mapping:345 |
| updatedAt | INT64 | Mapping:346，updatedAtMs |
| deleted | INT64 | Mapping:347，恒 0 |
| content / payload / title | STRING | Mapping:348-350，payload 为 JSON 字符串 |
| encPayload | BYTES | Mapping:48、92 |

## DiaryBook（12 字段，含 2026-12-20 补封面四字段）Mapping:375-391

| 字段 | 类型 | 依据 |
|---|---|---|
| bookId | STRING | Mapping:380 |
| updatedAt | INT64 | Mapping:381 |
| deleted | INT64 | Mapping:382，恒 0 |
| name / coverTheme / coverFont | STRING | Mapping:386-390 |
| sortOrder | INT64 | Mapping:388，Int64(book.sortOrder) |
| encPayload | BYTES | Mapping:48、92 |

## BookAssignment（5 字段）Mapping:412-426

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:418 |
| updatedAt | INT64 | Mapping:419 |
| deleted | INT64 | Mapping:420、422（身份与整包各写一份，同字段） |
| bookId | STRING | Mapping:423，解绑时省略 |
| encPayload | BYTES | Mapping:48、92 |

## Setting（4 字段）Mapping:443-460

| 字段 | 类型 | 依据 |
|---|---|---|
| key | STRING | Mapping:448 |
| updatedAtMs | INT64 | Mapping:449 |
| value | STRING | Mapping:450，读侧 string() Mapping:466 |
| encPayload | BYTES | Mapping:48、92 |

## Bookmark（4 字段）Mapping:475-492

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:481 |
| bookmarkedAt | INT64 | Mapping:482 整包写、读侧 int64() Mapping:501 |
| deleted | INT64 | Mapping:483，Int64(bookmark.deleted) |
| encPayload | BYTES | Mapping:48、92 |

## TrashEntry（4 字段）Mapping:510-535

| 字段 | 类型 | 依据 |
|---|---|---|
| entryId | STRING | Mapping:521 |
| deletedAt | INT64 | Mapping:522，Int64(item.deletedAt ?? 0) |
| payload | STRING | Mapping:523，TrashItem JSON 字符串 |
| encPayload | BYTES | Mapping:48、92 |

## ProfileAssets（9 字段）Mapping:553-582，asset 挂接 Sync:1540-1595

| 字段 | 类型 | 依据 |
|---|---|---|
| payload | STRING | Mapping:562，全集 JSON 字符串 |
| avatarHash | STRING | Mapping:564 |
| avatarUpdatedAt | INT64 | Mapping:565 直接赋值；全仓时间戳均为 Int64 毫秒，读侧身份白名单 Mapping:54。未逐字核到结构体声明（GitHub search 限流），按 INT64 建，导入前可再核一眼 |
| emojiHashes / commentHashes | LIST<STRING> | Mapping:566-570，[String] |
| avatarAsset | ASSET | Sync:1549 CKAsset |
| emojiAssets / commentAssets | LIST<ASSET> | Sync:1593 [CKAsset]，与 hashes 平行列表 |
| encPayload | BYTES | Mapping:48、92 |

## 自检

- 10 个类型齐（DiaryEntry/Draft/DiaryBook/BookAssignment/Setting/Bookmark/TrashEntry/
  ProfileAssets/EntryPurge/EntryAttachment），与 Mapping RecordType 一一对应。
- 每类型含 encPayload BYTES；无重复字段（生成脚本断言过）。
- ckdb 语法对照 Apple 官方《Integrating a Text-Based Schema into Your Workflow》grammar：
  DEFINE SCHEMA + RECORD TYPE name ( field TYPE, ... ); 列表型 LIST<STRING>/LIST<ASSET>，
  注释 //。与官方示例的差别只有两处且有意：不写系统字段（官方说隐式存在、非必需）、
  不写 GRANT（私有库，见上）。
- 字段总数 120：DiaryEntry 60、Draft 7、DiaryBook 12、BookAssignment 5、Setting 4、
  Bookmark 4、TrashEntry 4、ProfileAssets 9、EntryPurge 4、EntryAttachment 11。

## 2026-12-20 新增（专家严重2/3 同批，2026-12-20 09:48 已部署 Production 并回读核实 10 类型）

部署前备份：`backup-20261220/schema-before.ckdb`＋`SCHEMA-before.md`
（现行生产 8 类型/101 字段，本批不覆盖不改名，只加）。
部署后应为 10 类型/120 字段，旧类型字段逐字不变（DiaryBook 除外加四字段）。

- DiaryBook 补封面四字段（代码已写、生产缺失，带封面的本保存会被拒）：
  `coverImageKey STRING`、`coverColorHex STRING`、`coverHash STRING`
  （Mapping update/bookRecord、identity 白名单已含 coverHash）、
  `coverAsset ASSET`（Sync attachCoverAsset 挂接、E2E 时加密容器）。
  能同批加：纯新增字段、无改名无类型变更，旧客户端不写不读不受影响。
- EntryPurge（4 字段）：`entryId STRING`、`purgedAt INT64`（毫秒）、
  `deviceId STRING`、`encPayload BYTES`。recordName `purge-<entryId>`。
  明文身份 entryId/purgedAt，deviceId 经 writeFields 整包加密。
  语义：purge 恒胜离线编辑、永不清理；只留本机/本地独有篇不外发。
- EntryAttachment（11 字段）：`attachmentId STRING`、`entryId STRING`、
  `contentHash STRING`（字节 sha256 内容寻址）、`fileName STRING`、
  `storedName STRING`、`size INT64`、`mimeType STRING`、
  `updatedAt INT64`（毫秒）、`deleted INT64`（附件墓碑）、
  `asset ASSET`（字节，E2E 加密容器同媒体腿）、`encPayload BYTES`。
  recordName `attach-<attachmentId>`。明文身份 attachmentId/entryId/
  contentHash/size/updatedAt/deleted，fileName/storedName/mimeType 整包加密。

## 2026-12-21 新增（摆设审计第 3/4/9 条同步补腿，已部署 Production）

Production 现行 12 类型（2026-12-22 部署并回读核实，含退役的 PastSelfMessage）。
顺序：先导入 Development 验证、部署 Production 并回读，再发写新
字段的包；未部署时带新字段的保存被生产环境拒（日记/草稿/模板腿
失败重试，本地数据不丢，LAN 不受影响）。旧客户端不写不读新字段；
旧版写回会清掉新字段，靠本机保值（saveDay pinned/emotes）与有
字节设备补挂兜底，不丢本地。

- DiaryEntry 补四字段：`pinned INT64`、`pinnedAt INT64`（毫秒）、
  `emotes STRING`（EmoteCount JSON）、`transcriptText STRING`。
  经 writeFields 整包加密，未开启 E2E 时明文同正文口径。
- Draft 补两字段：`mediaHashes LIST<STRING>`（明文身份，引擎判定
  挂接）、`mediaAssets LIST<ASSET>`（平行列表同序同长，E2E 时
  字节加密容器）。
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
schema 再发写新字段的包。
