# 纯本地例外登记

机械守卫是 `tools/check-local-first.py`（只拦 PR diff 新增行，
覆盖 App/BearyWidget/BearyWatch/BearyWatchWidget/BearyShareExtension
全部生产 target；扩展 target 不许直连联网）。
本表登记现行例外与迁移残留，新增联网面先登记再写代码；
行尾 `// local-first: allow <理由>` 单行放行须同步本表。

## 现行口径

- 常规构建的日记正文/媒体/附件只经 iCloud 或局域网同步，不经 Beary 服务器；经用户明确授权的 WebDAV TestFlight 试用例外见「直连例外：WebDAV（TestFlight 试用）」。
- 新本机用户不需要且不应被引导到 Beary 登录；旧有效会话保留原迁移及兼容能力。Beary 服务器仅服务旧会话兼容、会员核验、公告与明确在线功能（含既有 MCP 收件箱及下列 TestFlight 设备登记）。无未撤销密钥或有效设备授权时，不启动对应 MCP 队列。
- 旧服务器回填（月历/标签）已加 `allowsBearyServerSync` 路线门，
  现行非云路恒拦，本地即终态。
- 数据驱动媒体 URL（videoUrl/videoPosterUrl）只认 https＋本站
  host 白名单（`BearyImageURLs.allowedMediaURL`）。
- 纯本地游客（无会话记录）不发 /me、不拉 Plus 权益配置、
  旧 server key 图不回源。
- 真实 TestFlight 主 App 的本机会员恢复，只在用户主动选择恢复购买后，复用既有会员证明核验通道；仅发送 Apple 签名的已购买 Plus 交易证明，不发送日记、安装编号、MCP 设备令牌或登记意图，不修改已绑定账号及购买流程。客户端只使用核验成功回执中的会员编号及短期核验有效期，必须复核当前有效购买与本机会话后才放行；续期仅在同次已确认的授权租期内核验，未确认、过期或失败不得授予权益。禁止在正式商店、侧载、模拟器或调试构建开启此新恢复通道。

## 系统年龄段（Apple 分发构建）

- 仅 Apple 分发真机、编译条件明确启用 `BEARY_DAR_SIGNED` 且具备 Declared Age Range 实际签名权限时，主 App 才可接入系统查询；SDK 检查构建不自动启用。自动流程从 iOS 26.4 起，先确认系统适用性和所需法规能力；手动核对仅真实 TestFlight、iOS 26.0 起。系统决定是否显示请求界面，不硬编码地区，不把未适用、未知、拒绝或失败当作成年或监护同意。
- 返回值仅在当前有效本机会话中处理；系统 sheet 暂时失活不等于真实进入后台，锁定、真实退后台、身份或清除代次变化使原结果无效。不把年龄范围绑定 UID、持久化或发送到 Beary 服务器，不改变本地隐私及既有年龄政策。实际系统请求取决于已签名权限及平台适用条件。

## 直连例外：MCP 设备首次登记（TestFlight）

- 普通主 App 仅真机、非调试、appstore 渠道、sandboxReceipt 及正确 App bundle 同时满足，且为确认本机身份时，按用户主动授权的读写范围接入 `https://teddyhn.com/mcp`。正式版、侧载、模拟器不得沿用此新增设备入口；旧账号及内部隔离路径保持各自限制。
- 会员证明核验使用 `/membership/v1/resolve`，登记使用 `/device/v1/registration-challenge` 和 `/device/v1/registration-complete`；按实际流程传 Apple 签名购买或 AppTransaction 证明、设备管理授权、短期单次登记意图、挑战编号、设备公开密钥及持钥/App Attest 证明。客户端不持久化登记意图，不复用已经消耗或过期的登记意图，不向会员证明通道上传日记。核验失败、过期、身份不符或撤销时不得授予或继续授权；启动撤销先停用本机连接；后台确认前保留管理令牌供重试，未确认的状态不能宣称已撤销。后台确认后清理本机凭据；如本机管理令牌清理失败，保留撤销确认标记和管理令牌供重试清理，不恢复连接、不重复把后台撤销算失败。设备后续命令仍受已选范围、本机隐私与有效会员/设备租期约束。
- 此条仅记录已合入的客户端路由和边界；后台实现、App Attest 签名权限及真实运行须另行确认，不能以入口显示或 UID 代替实际授权。会员手动恢复不使用设备管理授权或登记意图（见「现行口径」中的本机会员恢复）。

## 迁移残留（已知、待收）

- 登录态旧 server key 图片仍可回源补字节：存量唯一副本可能
  只在服务器；媒体迁移完成并有退役标记后整刀关闭。
- 只留本机篇的旧 key 图：图片加载器无条目上下文，仍可能回源；
  待加载器带条目上下文或迁移完成再收。
- 草稿语音/附件字节未跨设备：只同步元数据，字节腿待新协议。

## 登记层

守卫 `REGISTERED_PREFIXES` 为整文件豁免的登记层（API 定义、
同步 transport、例外功能），清单以脚本为准，增删同步本表说明。

## 直连例外：WebDAV（TestFlight 试用）

- `BearyWebDAV.trial`：调试构建须设置 `BearyDAVDeviceTrial=YES`；非调试构建只在真机、渠道为 `appstore` 且收据为 `sandboxReceipt` 的 TestFlight 上显示。正式商店版和侧载 beta 不显示。显示入口不会连接服务器或自动上传。若本机留有已开始但未完成的安装事务，则无论发布渠道，都只允许认证后在本机完成该事务，不放开网络；事务完成后非试用版入口消失。
- 已确认的账号或本机用户在设置 → 同步指定 HTTPS 目录。`BearyDAVWire` 向该端点发送 Basic 认证凭据，PROPFIND 核对目录，连接已有库时读取验证，新建时写入空库。写入能力检查用随机临时对象做条件 PUT、GET 回读及 ETag 校验，条件 DELETE 清理该对象。
- 连接后默认手动同步。当前配置手动同步经远端核验后，用户另行确认并重新通过写入检查才授权自动同步，授权绑定账号、库和凭据版本。启动或符合条件的保存可调度，遵守仅 Wi-Fi 设置。退后台中止，回前台可续排被打断的自动任务。启用 iCloud 同步时禁止 WebDAV 传输，仍可在本机暂停自动同步。
- 双向传输的加密内容可含日记正文、照片、实况视频、录音、视频、附件、日记本及归属、书签、回收站快照和删除或撤回记录。初次连接排除本机存量，纳入符合条件的旧篇和独立日记本需分别选择。暗格、仅本机、锁定及含引用的篇目不上传正文和关联媒体。服务端可见请求路径和传输大小。

## 直连例外：itunes.apple.com

机器校验读本节：`python3 scripts/check-itunes-exception-registry.py`。
代码里出现 `itunes.apple.com` 而本节缺失，或下列字段任一为空，校验失败。

- host: itunes.apple.com
- trigger: 选歌页输入非空搜索词，防抖 350ms 且任务未取消后，调用 `searchCatalog`。按当前地区、中文再试 TW/HK、最后 US 的顺序请求；某一地区已有结果即停止。
- send: `GET https://itunes.apple.com/search`，查询参数 `term`（用户输入的搜索词）、`media=music`、`entity=song`、`country`（上述地区码）、`limit=20`。走 `URLSession.shared`，不带日记正文、附件或账号资料。
- receive: JSON `results` 中的 `trackId`、`trackName`、`artistName`、`artworkUrl100`、`previewUrl`、`trackViewUrl`。没有 `trackName` 的条目丢弃。封面 URL 仅作元数据保存，检索返回不触发封面下载。
- fallback: 非 200、解码失败或该地区空结果时继续下一地区。全部地区都失败则抛出最后一次错误，选歌页显示搜索失败并清空列表。全部地区成功但无结果则返回空列表，显示无结果。封面加载失败时保留占位图标。


## 直连例外：歌曲封面和点播

- 游客与登录用户相同。打开选歌页、展示最近或搜索结果、绑定编辑器或时间线、复用和回到前台只查本机缓存，缺图显示占位，不预取、不自动重试。
- 在选歌列表、时间线或编辑器，只有封面可用的歌曲由原播放控件提供「加载封面」。同时有播放或跳转入口时，可从控件长按菜单或 VoiceOver 自定操作单独加载，不播放、不跳转。编辑器左侧仍用于换歌或删除。
- 主动播放预览可补图。暂停、单独打开 Apple Music 不补图。只使用该曲 HTTPS 封面 URL，不附加日记或身份字段，不带 Cookie。播放沿用单个 AVPlayer。时间线在同一会话、同一篇和同一首歌的普通刷新中保留原按钮，不重启播放或下载。
- 离页、行离屏或复用、会话失效、重新上锁时取消对应请求，旧回调不得更新新行。选歌页退出时也取消目录查询与识曲。歌曲元数据的保存、同步与备份独立于加载。

## 直连例外：ShazamKit 听歌识曲（选歌）

- trigger: 选歌页用户主动点听歌识曲后，`BearySong.swift` 的
  `SHSession` 开始匹配；不点不发，搜索目录走上方 itunes 登记例外。
- send: 麦克风音频的 Shazam 签名经系统 ShazamKit 发给 Apple
  匹配，不带日记正文、附件或账号资料；原始录音不落盘上传。
- receive: 匹配到的歌曲信息（歌名/艺人等），选中后挂编辑器
  meta 行；无匹配/失败在选歌页提示，不静默。
- 守卫口径: `SYSTEM_NET_REGISTERED` 只对 `BearySong.swift` 豁免
  `ShazamKit`/`SHSession`/`SHSignature` 三个 token，不整文件放行。
  MusicKit 当前未接入（目录搜索不依赖 MusicKit 授权/订阅）；
  将来接入须先在本表登记 trigger/send/receive/fallback 再写代码。

## 本机播放器（编辑器原篇视频预览）

- BearyComposerMedia.swift 与 BearyComposerViewController.swift 的 AVPlayerItem / AVPlayerViewController 窄行登记只接已存在且重新核对的本机文件 URL。
- 触发：用户点选中视频海报；原篇回填必须通过当前主档同 ID / 同 key、隐私、删除及会话代次核对。
- 网络发送/接收：无，不回源、不取签名链接、不登记新媒体。哈希源只读校验，通过 MIME 覆盖直接引用原文件，不创建独立副本/硬链接；已选草稿保留本机预览。
- 失败：缺文件、媒体校验失败、原生播放器失败沿现有不可预览提示；会话、清除、替换和隐私代次作废时取消播放。

## 编辑器本机检查点快照

- BearySnapshot.swift 的记录写入前只读取 `baseDirectory` 构造的本机 JSON 路径，并核 `isFileURL`；无网络发送、接收或回源；读坏则不覆写。只登记该行。

- BearyComposerPublish.swift 原编辑器媒体组装只读 `editorLocalMediaURL` 已有本机候选，额外核 `isFileURL`；不触发回源或无票旧媒体迁移。该行无网络。

## Legacy recording recovery journal (local only)

- `BearyRecordingRecovery.swift`: only the two narrowly marked `Data(contentsOf:)` calls read the local transfer journal in the app-support voice directory, with `isFileURL` verified before read/write. No network, remote lookup, media download or upload. Failed verification or reading retains the source and journal for retry.

## Editor recording recovery (local only)

- On action or restart, only the marked read in BearyRecordingRecovery.localReferenceData reads local recording markers, single-use unpublished capture proofs, retirement receipts or editor checkpoints. It requires a file URL under the local store supplied by the caller. No network request, download or upload. Unknown or unreadable evidence leaves the marker and audio in place.
- BearyDraftStore.CommitFiles.existingRows reads only the current local draft file under the write lock before bulk replacement. Recording retirement receipts live beside the local voice directory under its existing clear prefix. They contain only the random capture identifier.
