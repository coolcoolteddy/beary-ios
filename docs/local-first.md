# 纯本地例外登记

机械守卫是 `tools/check-local-first.py`（只拦 PR diff 新增行）。
本表登记现行例外与迁移残留，新增联网面先登记再写代码；
行尾 `// local-first: allow <理由>` 单行放行须同步本表。

## 现行口径

- 日记正文/媒体/附件只经 iCloud 或局域网同步，不经 Beary 服务器；
  服务器只管账号、Plus 状态、公告与明确在线功能（如 MCP 收件箱，
  无未撤销密钥时完全停跑）。
- 旧服务器回填（月历/标签）已加 `allowsBearyServerSync` 路线门，
  现行非云路恒拦，本地即终态。
- 数据驱动媒体 URL（videoUrl/videoPosterUrl）只认 https＋本站
  host 白名单（`BearyImageURLs.allowedMediaURL`）。
- 纯本地游客（无会话记录）不发 /me、不拉 Plus 权益配置、
  旧 server key 图不回源。

## 迁移残留（已知、待收）

- 登录态旧 server key 图片仍可回源补字节：存量唯一副本可能
  只在服务器；媒体迁移完成并有退役标记后整刀关闭。
- 只留本机篇的旧 key 图：图片加载器无条目上下文，仍可能回源；
  待加载器带条目上下文或迁移完成再收。
- 草稿语音/附件字节未跨设备：只同步元数据，字节腿待新协议。
- 留话（过去的自己）未接 iCloud/LAN 传输腿：只存本机，
  待 CloudKit schema 与 LAN op 设计后接。

## 登记层

守卫 `REGISTERED_PREFIXES` 为整文件豁免的登记层（API 定义、
同步 transport、例外功能），清单以脚本为准，增删同步本表说明。
