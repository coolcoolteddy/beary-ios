import UIKit

// Client revision 2027-01-01, Chinese and English issued together.
// Version 2026-12-22, Chinese and English issued together.

enum BearyLegalTexts {
    static let version = "2027-01-01"
    static let privacy = """
隐私政策

版本：2027-01-01 · 生效日期：2027 年 1 月 1 日 · 最后更新：2027 年 1 月 1 日

一、谁负责处理信息

本政策说明 Beary 应用（以下简称“本应用”）如何收集、使用、存储与保护你的信息。

运营者：Cubby（运营者：Holden Lih）。隐私联系邮箱：hi@teddyhn.com。你也可以通过 App 内“设置 → 反馈”联系我们；请勿在反馈中填写密码、验证码或仍可使用的登录凭据。

Beary 是本地优先的个人日记应用。不登录也可以写日记。通过 App 打开的外部网站或服务（如 Apple 登录页）适用各自的隐私政策。

二、日记与媒体存放在哪里

日记正文、照片、视频、文件和语音默认只保存在你的设备上，不经过 Beary 服务器；语音转文字是你主动开启的例外，见第四条。照片和视频按原图保存。个人设置和头像不随日记同步。评论、批注及评论图片默认保存在本机，不经过 Beary 服务器。旧版本曾保存在服务器上的头像、自定义表情与评论副本，仅用于你本人设备下载迁移，将在迁移宽限期结束后删除。

你开启同步后，以下内容按你选择的方式同步：日记正文、照片、视频、语音、文件附件（含暗格内日记的附件）、草稿、日记本与归属、回收站与删除记录。iCloud 同步经你的 Apple ID 在你的设备之间进行；局域网同步在你的设备之间直接进行。不开启同步，就不会发送同步数据。标为“只留在这台手机”的内容不参与同步；编辑文字快照只保存在本设备，不参与同步。符合同步条件的日记，其评论、评论图片和批注可随日记同步。删除日记后，删除记录会随同步传播到你的其他设备并长期保留，只用于让各设备一致地删除，不含日记正文。旧版本曾同步到 WebDAV 服务器或 Dropbox 账号的副本不会被本应用删除，App 内也不再有入口查看；如需删除，请到你自己的 WebDAV 服务器或 Dropbox 账号里手动删除 Beary 的同步目录。

暗格和上锁只在本设备上控制查看，相关标记随你选择的同步方式一同同步。生物识别锁与隐私遮罩只在本设备生效，不上传服务器。

缓存保存在本设备；草稿随你选择的同步方式同步（标为“只留在这台手机”的草稿不参与）。删除日记后进入回收站，免费保留 30 天、Plus 保留 90 天，期满清除，附件副本随之一并清除；删除记录按上一段长期保留。编辑文字快照保留近 30 天，星标快照长期保留，均只保存在本设备，不参与同步。普通导出和普通备份不包含暗格、上锁或只留在这台手机的日记。

三、账号与会员信息

登录是可选的。服务器只保存提供账号与会员服务所必需的信息：

邮箱地址 — 发送登录验证码、重要通知 — 邮箱验证码登录使用

Apple 登录标识 — Apple 登录时由 Apple 提供，用于创建账号 — 仅 Apple 登录时产生

Google 登录标识与邮箱 — Google 登录时由 Google 提供，用于创建账号；姓名仅在新账号首次登录时用于填写昵称 — 仅 Google 登录时产生

UID — 账号标识，全站唯一 — 注册时自动分配，不可修改

昵称 — 在 App 内显示 — 选填

Passkey 凭据 — 你创建 Passkey 登录时保存的公钥凭据 — 仅在使用 Passkey 登录时产生

会员状态 — 判断 Plus 权益是否有效 — 购买与恢复购买时核对

设备型号、系统版本、应用版本 — 识别登录设备，展示在登录设备列表

登录方式、登录时间、登录 IP — 登录记录与安全审计

登录凭证保存在设备钥匙串中，不以明文存储。会话 Cookie（teddy_session）用于保持登录状态，有效期 30 天，HttpOnly；退出登录时清除。

普通用户账号不设密码，邮箱登录使用 6 位数字验证码，有效期 5 分钟；仅 App Store 审核演示账号可使用密码登录。支付通过 Apple 内购完成，本应用不直接收集银行卡等支付信息；会员权益由 RevenueCat 协助核对。

纯游客（未登录且从未在本设备登录过）冷启动不向服务器请求公告或远程配置。已登录或曾登录时，应用会请求公开公告；该请求不带账号 Cookie 和设备标识，公告已读状态只保存在本机。

四、位置、天气与导入

自动获取定位与自动获取天气默认开启，你可以在“设置 → 隐私”里分别关闭。自动获取定位开启且你已授权定位时，打开新日记编辑器会自动读取一次当前位置，坐标发送给 Apple 解析地名（逆地理编码与附近地点搜索），解析出的地名、地址与经纬度填入这篇日记的草稿，你可以改选或清除；保存后随日记存放在本设备及你选择的同步位置（标为“只留在这台手机”的不参与同步），不单独上传 Beary 服务器。关闭自动获取定位后不再自动读取当前位置，你仍可以手动搜索地点添加，搜索词与所选地点坐标会发送给 Apple 完成地点搜索与地名显示；不授权定位也可以直接搜索地点添加。

自动获取天气开启时，按日记地点或当前位置的坐标自动获取天气：经纬度在发送前按 0.1° 取整（约 11 公里格），经 api.teddyhn.com 中转发送给 Open-Meteo，只用于返回天气数据。没有可用坐标时（如定位关闭、未授权或读取失败），天气请求不带坐标，服务器按请求 IP 所在地区估算天气。关闭自动获取天气后不再自动发送天气请求，你仍可以手动选择天气。

导入日记时，文件在本设备解析。未知格式需要 AI 识别时，须先登录并经你同意后才发送；发送前会做脱敏处理，只发送文件结构与少量截断样本，不发送日记全文和照片。脱敏为自动处理，不能保证样本中不含任何可识别信息；识别结果经你确认后，才在本设备完成导入。

你主动使用 MCP 记日记时，提交的文字会经服务器排队，待 App 打开时写入你的日记；队列内容在服务器保留至 App 取走或你撤销密钥为止。MCP 密钥由你创建和删除，请勿把密钥告诉他人；没有未撤销的 MCP 密钥时，App 不会拉取 MCP 队列。

语音转文字由你主动开启：只有你主动选择云端转录并同意后，录音才会经 Beary 服务器转发给转录服务（SiliconFlow）处理，服务器不保存录音；转录出的文本在服务器缓存 30 天，用于失败重试时取回结果，期满删除。不选择云端转录，录音就不会发送给转录服务。同步与转录相互独立：开启同步后，符合条件的日记录音仍可随日记同步。

五、权限和你的选择

照片：仅在你选择图片时读取所选照片，不读取整个相册。

位置：自动获取定位默认开启，打开新日记编辑器时读取当前位置；可以在“设置 → 隐私”关闭自动获取定位，或在系统设置撤销定位授权。关闭后仍可手动搜索地点，见第四条。

通知：写日记提醒等通知由本设备发出。拒绝通知权限只影响提醒功能。

生物识别：用于解锁本机内容，不上传服务器。

拒绝某项可选权限只影响依赖它的功能。退出登录不会删除本设备上的日记。

你主动发送反馈时，反馈文字、你附带的图片或文件，以及你选择附带的诊断日志会发送给 Cubby，仅用于处理你的反馈；请勿在反馈中填写密码、验证码或仍可使用的登录凭据。

六、信息的共享与第三方服务

不出售你的个人信息，不把你的个人信息提供给第三方用于广告投放或用户画像。本应用内无广告，不接入第三方广告追踪。仅在提供服务所必需时，由服务提供方处理你的信息，不另作他用。法律法规要求时，依法披露。

服务提供方 — 处理的信息 — 用途

Cloudflare — 账号、会员、设备与登录信息，访问请求信息（IP、请求时间、接口路径） — 服务器托管与存储、人机验证（Turnstile）、邮件路由

Resend、Brevo、Sendflare — 邮箱地址、邮件内容 — 发送登录验证码与通知邮件

Apple — Apple 登录标识；你开启 iCloud 同步时同步的日记与媒体；位置坐标与地点搜索词；系统诊断信息 — Sign in with Apple、iCloud 同步、逆地理编码与 MapKit 地点搜索、App 分发、内购与系统诊断

Google — Google 登录标识、邮箱，及新账号首次登录时的姓名 — Google 登录，仅在你使用 Google 登录时

RevenueCat — 账号标识、购买与权益状态 — 核对 Plus 会员权益

Open-Meteo — 按 0.1° 取整的经纬度（经 api.teddyhn.com 中转）— 天气数据

SiliconFlow — 导入识别时的文件结构与少量截断样本、你主动转录时发送的录音 — 识别导入文件的字段对应关系、语音转文字

不同服务可能位于不同国家或地区。本隐私政策页面本身不加载第三方脚本、字体或分析组件。

七、保留期限

账号信息 — 账号存续期间 — 注销后立即删除，见第八条

登录验证码发送记录 — 2 小时 — 到期清除

访问日志与 IP — 仅用于限流与安全防护 — 随防护窗口结束删除，不长期保存

管理操作审计记录 — 长期保存 — 仅 Cubby 可见，不自动清理

财务记录 — 按法律法规要求保存 — 注销后仍保留购买与财务记录

转录文本缓存 — 30 天 — 期满删除，见第四条

MCP 队列内容 — 保留至 App 取走或密钥撤销 — 取走或撤销后删除

反馈邮件与附件 — 处理反馈所需期间 — 处理完毕后按邮件保留规则清理

删除记录（墓碑） — 长期保留 — 只含日记标识与删除时间，不含正文，用于各设备一致删除

登录凭证保存在设备钥匙串中。卸载应用不应被视为凭据已全部删除；换设备或不再使用时，请先在设置页退出登录或注销账号。

八、你的权利

在应用内查看和修改你的账号信息与日记；通过导出功能自助导出数据副本，也可以联系 hi@teddyhn.com 索取，我们将在 15 个工作日内以常用格式提供。

账号注销：设置 → 账号与隐私 → 注销账户。两次确认并完成身份验证后，点确认删除立即生效：账号及服务器上的相关信息全部删除，不可恢复。注销不删除本设备上已保存的日记；如需删除，请在应用内删除或卸载应用并清理本机数据。Cubby 账号不能注销。

退出登录即撤回登录授权；注销账号即撤回全部授权。认为我们的处理侵犯你的权益，可向网信、工信部门投诉，或联系我们协商。收到你的请求后，我们将在 15 个工作日内回复；核实身份仅要求与请求风险相称的必要信息，不会要求你提供账户密码或完整验证码。

九、安全

我们通过访问控制、加密传输与凭据保护措施降低信息泄露风险。请妥善保管你的设备与登录验证码，留意账号的登录设备列表。

发生或可能发生个人信息泄露、篡改、丢失等安全事件时，我们将及时采取补救措施，调查影响范围，并依法向有关主管部门报告。依法需要通知你时，我们会通过邮箱或应用内通知说明相关情况；难以逐一通知时，将依法采用公告等方式。

如发现与 Beary 有关的信息安全问题，请联系 hi@teddyhn.com，报告时请勿附上仍可使用的密码或验证码。

十、未成年人保护

14 岁以下未成年人使用本应用，应获得监护人同意。如发现未成年人信息被不当收集，请监护人联系 hi@teddyhn.com（请说明与未成年人的关系），我们将在核实后 15 个工作日内删除相关信息。本应用目前没有年龄核验机制。

十一、我们不收集的信息

真实姓名、身份证号、电话号码、家庭住址；通讯录；银行卡等支付信息；第四条所述日记地点之外的位置轨迹（本应用只在使用期间按第四条读取位置，不做后台定位）。

十二、政策更新

本政策可能因功能变更、法律要求而更新。每一版都在本页顶部写明版本号和生效日期。变更时会在应用内以公告提示，提示里写明新版本号、生效日期和主要改了什么，并可打开新版全文；一般文字修正只更新版本号、生效日期和下面的变更记录。旧版本我们会存档，你可以发邮件到 hi@teddyhn.com 索取。继续使用即视为接受新政策；如不同意，请停止使用并注销账号。

变更记录：2027-01-01：更正录音、评论和批注的同步说明，区分设备同步与云端转录；明确个人设置和头像不随日记同步。本次文字更正不改变同步范围。2026-12-22：品牌表述统一为 Cubby（运营者：Holden Lih）；政策与协议变更提示改为变更时在应用内以公告提示，不再承诺提前 30 天（停止运营至少提前 30 天公告不变）；纯游客冷启动不请求公开公告与远程配置。2026-12-20：发布英文版，中英同版；运营主体统一为 Holden Lih，补封禁申诉与永久档边界；同日按现行同步范围对齐本政策（草稿、附件、删除记录随同步，快照与批注不随同步，旧 WebDAV/Dropbox 副本须自行删除），补齐 Passkey、登录 IP、MCP 队列、反馈与保留期限说明（均为既有功能的说明补齐，不新增收集范围）。同日：同步只保留 iCloud 与局域网，删除其他同步方式的说明；补上未登录请求公开公告的说明（不带账号 Cookie 和设备标识、已读只存本机）；2026-12-19：补上 Dropbox 同步、Google 登录与第三方服务说明，写明版本号、生效日期与变更提示方式（本次为补齐既有功能说明，不新增收集范围、不改变使用目的）；2026-12-17：位置与天气说明与实际行为对齐（自动获取定位与自动获取天气默认开启、可在设置关闭，天气坐标按 0.1° 取整）；2026-12-13：头像、自定义表情与日记评论改存设备本地，账号信息表去掉头像；2026-12-12：新增语音转文字说明（录音经服务器转发、转录文本缓存 30 天）；2026-12-12：按本地优先版重写，删除社交功能相关条款，写明媒体不经服务器；2026-12-09：注销改为立即删除；2026-11-24：v2 全面重写。

十三、联系我们

邮箱：hi@teddyhn.com

我们将在 15 个工作日内回复你的隐私相关咨询。
"""

    static let terms = """
用户协议

版本：2027-01-01 · 生效日期：2027 年 1 月 1 日 · 最后更新：2027 年 1 月 1 日

引言

欢迎使用 Beary（以下简称“本服务”）。Beary 是本地优先的个人日记应用，由 Cubby（运营者：Holden Lih）运营。联系邮箱：hi@teddyhn.com。

请在使用前仔细阅读本协议。使用本服务即视为你已阅读、理解并同意本协议全部条款。如不同意，请勿使用。

第一章 账户

1.1 注册与登录

不登录也可以写日记，日记保存在本设备。登录用于账号与会员服务。

登录方式包括邮箱验证码、Apple 登录、Google 登录、Passkey 等。普通用户账号不设密码，邮箱验证码为 6 位数字，有效期 5 分钟；仅 App Store 审核演示账号可使用密码登录。注册即表示你确认该邮箱为你本人所有。每个邮箱对应唯一账户，系统自动分配 UID，UID 不可修改。

请勿将验证码告知他人。因验证码泄露导致的损失由你自行承担。本服务可能拒绝明显为临时或一次性邮箱的注册。一台设备同时只登录一个账号；同一账号可以在你的多台设备上登录。

1.2 账户安全

如发现账户异常，请立即联系 hi@teddyhn.com。本服务有权在检测到异常登录时要求重新验证。连续输错验证码将被临时限制。

1.3 账户注销

登录后在 App 内自助注销（设置 → 账号与隐私）。两次确认并完成身份验证后，点确认删除立即生效：账号及服务器上的相关信息全部删除，不可恢复；所有设备退出登录。注销不删除本设备上已保存的日记。购买与财务记录按法律法规要求保留。

1.4 账户封禁

以下情形本服务有权封禁账户：冒用他人邮箱注册；批量注册、机器注册；恶意攻击本服务、对他人数据进行非法获取。封禁分为限时封禁与永久封禁；封禁期间所有设备将被强制退出登录。如你认为封禁有误，可发邮件到 hi@teddyhn.com 申诉，我们将在 15 个工作日内回复核实结果。

第二章 日记与数据

2.1 本地优先

日记正文、照片、视频、文件和语音默认只保存在你的设备上，不经过 Beary 服务器。照片和视频按原图保存，每篇最多 9 张图片。

你开启同步后，日记、媒体、文件附件、草稿、日记本与归属、回收站与删除记录按你选择的方式同步：iCloud 或局域网。标为“只留在这台手机”的内容和编辑文字快照不参与同步。符合条件的日记可一并同步评论、批注和录音；云端转录需另行同意。个人设置和头像不随日记同步。同步服务的可用性取决于相应服务提供方与你的网络和设备状态。

2.2 基本规则

写日记、编辑不限时间。删除后进入回收站，免费保留 30 天、Plus 保留 90 天，期满清除。收藏是私人书签，仅你本人可见。分享为图片由你主动生成和发送，发送前请确认图片内容。

暗格与上锁在本设备上控制查看。请妥善保管设备与解锁方式；忘记设备解锁方式可能导致内容无法查看。

2.3 数据备份

本地数据依赖你的设备与你选择的同步方式。请自行开启同步或定期导出备份。因设备损坏、丢失、误删或同步服务故障造成的数据丢失，本服务无法恢复。

2.4 内容责任

你对自己记录和分享的内容承担全部法律责任。不得利用本服务从事违反法律法规的活动，不得侵犯他人合法权益。

第三章 Beary Plus

Plus 是 Beary 的会员服务，通过 Apple 内购开通，共三档：包月、包年、永久（一次付清）。实际价格与权益以 App 内 Plus 页和 Apple 付款页为准，不同地区或优惠活动下价格可能不同。

包月和包年是自动续费订阅：到期前 24 小时内，Apple 会自动从你的 Apple ID 扣下一期费用并续期，续费价格以 Plus 页和 Apple 通知为准。不想续费的，请在到期前至少 24 小时取消：打开 iPhone「设置 → 你的 Apple ID → 订阅 → Beary Plus」取消，或用 App 内 Plus 页的管理订阅入口。取消后 Plus 权益可以用到本期结束，本期已付的费用不因取消退回；退款按 Apple 的规则处理。订阅到期且未续费后，Plus 权益停止，已保存的日记和媒体不受影响。

永久档是一次付清、无自动续费，不按月或按年到期。永久权益跟购买它的 Beary 账号走，不跟 Apple ID 走；注销账号即失效，注销后重新注册不恢复。它指的是：在 Beary 服务存续期间，你购买的账号可以长期使用购买时 Plus 页所列的 Plus 权益。它不包括今后另行收费的新服务，也不包括你使用 iCloud 等第三方服务可能产生的费用。如果 Beary 停止运营或 Plus 服务终止，我们会至少提前 30 天在应用内公告；你本设备上已保存的日记不受影响，退款或补偿按 Apple 的规则和法律法规处理。

第四章 合理使用

不得对本服务进行 DDoS 攻击、漏洞扫描、SQL 注入等恶意行为；不得编写爬虫批量抓取（正常搜索引擎除外）；不得批量注册账户；不得逆向工程、试图获取他人数据；不得冒充 Cubby。

为保障服务稳定，本服务实施限流措施，超限将被临时限制。违规视情节轻重处理：警告、限流、临时封禁、永久封禁。

第五章 免责声明

本服务按“现状”提供，不保证不间断可用，不保证无错误。本服务有权进行维护、升级和功能调整；变更时会在应用内以公告提示。


在法律允许的最大范围内，因不可抗力或第三方服务故障导致的服务中断，本服务不承担责任；本服务不对间接损失（包括利润损失、数据丢失）承担责任；累计赔偿责任不超过你过去 12 个月向本服务实际支付的费用总额；因故意或重大过失造成损害的，不适用前述责任限制。

第六章 知识产权

本服务的域名、设计、代码、文案、logo（另有约定的除外）归 Cubby 所有。未经许可，不得复制、改编、用于商业用途。

你的日记内容版权归你所有。本服务仅在提供账号、会员、同步中转等你主动使用的功能所必需的范围内处理相关信息，不取得你日记内容的展示或使用授权。

如权利人认为侵权，请联系 hi@teddyhn.com，我们将及时处理。侵权投诉请附权利证明、侵权内容链接与联系方式，我们将在 15 个工作日内处理。

第七章 协议变更

本协议可能因功能调整、法律要求而更新。每一版都在本页顶部写明版本号和生效日期。变更时会在应用内以公告提示，提示里写明新版本号、生效日期和主要改了什么，并可打开新版全文；一般文字修正只更新版本号、生效日期和下面的变更记录。旧版本我们会存档，你可以发邮件到 hi@teddyhn.com 索取。继续使用即视为接受；如不同意，请停止使用并注销账户。

变更记录：2027-01-01：更正录音、评论和批注的同步说明，区分设备同步与云端转录；明确个人设置和头像不随日记同步。本次文字更正不改变同步范围。2026-12-22：品牌表述统一为 Cubby（运营者：Holden Lih）；政策与协议变更提示改为变更时在应用内以公告提示，不再承诺提前 30 天（停止运营至少提前 30 天公告不变）；纯游客冷启动不请求公开公告与远程配置。2026-12-20：发布英文版，中英同版；运营主体统一为 Holden Lih，补封禁申诉、责任限制例外与永久档边界（跟账号、注销失效、停运至少提前 30 天公告）；同日同步范围与注销步骤与实际行为对齐。此前：2026-12-20：同步只保留 iCloud 与局域网，删除其他同步方式的说明；2026-12-19：补上 Dropbox 同步，写明 Plus 自动续费、取消方式与永久档范围，写明版本号、生效日期与变更提示方式（本次为补齐既有功能与 Plus 档位说明）；2026-12-17：删除与日记无关的网站条款，写明审核演示账号密码例外；2026-12-12：按本地优先版重写，删除社交功能相关条款；2026-12-09：注销改为立即删除；2026-10-19：首版发布。

第八章 争议解决

本协议适用中华人民共和国法律。因本协议引起的争议，双方应友好协商；协商不成的，提交运营者所在地人民法院管辖。本协议任一条款无效，不影响其他条款效力。

第九章 联系方式

邮箱：hi@teddyhn.com

一般咨询：15 个工作日内回复。紧急安全问题请在邮件标题注明。
"""

    static let privacyEN = """
Privacy Policy

Version: 2027-01-01 · Effective date: 1 January 2027 · Last updated: 1 January 2027

1. Who is responsible for processing information

This policy explains how the Beary app (the "App") collects, uses, stores and protects your information.

Operator: Cubby (operator: Holden Lih). Privacy contact email: hi@teddyhn.com. You can also contact us in the App via "Settings → Feedback"; please do not include passwords, verification codes or login credentials that are still usable in your feedback.

Beary is a local-first personal diary app. You can write a diary without logging in. External websites or services opened through the App (such as Apple's sign-in page) are subject to their own privacy policies.

2. Where diaries and media are stored

Diary text, photos, videos, files and voice recordings are stored only on your device by default and do not pass through Beary's servers; speech-to-text, which you turn on yourself, is an exception, as described in Section 4. Photos and videos are saved in their original form. Personal settings and avatars do not sync with entries. Comments, annotations and comment images are stored locally by default and do not pass through Beary's servers. Copies of avatars, custom emoji and comments that older versions stored on the server are used only for migration downloads to your own devices and will be deleted after the migration grace period ends.

After you turn on sync, the following are synced in the way you choose: diary text, photos, videos, voice recordings, file attachments (including attachments of diaries in the vault), drafts, diary books and their assignments, the trash and deletion records. iCloud sync takes place between your devices through your Apple ID; local-network (LAN) sync takes place directly between your devices. If you do not turn on sync, no sync data is sent. Content marked "Only on this phone" does not take part in sync; text-edit snapshots stay on this device and are not synced. Comments, comment images and annotations can sync with eligible entries. After you delete a diary, a deletion record is propagated to your other devices through sync and retained long-term, solely so that all devices delete consistently; it contains no diary text. Copies that older versions synced to a WebDAV server or a Dropbox account are not deleted by the App, and the App no longer has any entry point to view them; to delete them, manually delete the Beary sync folder on your own WebDAV server or in your Dropbox account.

The vault and locking control viewing only on this device, and the related markers are synced together with the sync method you choose. The biometric lock and privacy shield take effect only on this device and are not uploaded to a server.

Cache is stored on this device; drafts are synced by the sync method you choose (drafts marked "Only on this phone" do not take part). A deleted diary goes to the trash, where it is kept for 30 days on the free plan and 90 days with Plus, and is then cleared together with its attachment copies; deletion records are retained long-term as described above. Text-edit snapshots are kept for the most recent 30 days, and starred snapshots are kept long-term; both are stored only on this device and do not take part in sync. Ordinary exports and backups exclude vault, locked and device-only entries.

3. Account and membership information

Logging in is optional. The server stores only the information necessary to provide account and membership services:

Email address — to send login verification codes and important notices — used for email verification-code login
Apple sign-in identifier — provided by Apple when you sign in with Apple, used to create the account — generated only when you sign in with Apple
Google sign-in identifier and email — provided by Google when you sign in with Google, used to create the account; your name is used only at a new account's first login to fill in the nickname — generated only when you sign in with Google
UID — account identifier, unique across the service — assigned automatically at registration and cannot be changed
Nickname — displayed in the App — optional
Passkey credential — the public-key credential saved when you create a Passkey login — generated only when you use Passkey login
Membership status — to determine whether Plus benefits are in effect — checked at purchase and when restoring a purchase
Device model, system version, app version — to identify logged-in devices and display them in the logged-in devices list
Login method, login time and login IP address — login records and security auditing

Login credentials are stored in the device keychain and are not stored in plain text. A session cookie (teddy_session) is used to keep you logged in; it is valid for 30 days and is HttpOnly, and it is cleared when you log out.

Ordinary user accounts have no password; email login uses a 6-digit verification code valid for 5 minutes. Only the App Store review demo account can log in with a password. Payment is completed through Apple in-app purchases, and the App does not directly collect bank card or other payment information; membership benefits are verified with the assistance of RevenueCat.

A pure guest (not logged in and never logged in on this device) does not request announcements or remote configuration from the server on cold start. When you are logged in or have logged in before, the App requests public announcements; that request carries no account cookie and no device identifier, and announcement read state is stored only on this device.

4. Location, weather and import

Automatic location and automatic weather are on by default, and you can turn each off separately in "Settings → Privacy". When automatic location is on and you have granted location permission, opening a new diary editor automatically reads your current location once; the coordinates are sent to Apple to resolve place names (reverse geocoding and nearby place search), and the resolved place name, address and latitude and longitude are filled into the draft of that diary, where you can change the selection or clear it. After saving, they are stored with the diary on this device and in the sync location you choose (content marked "Only on this phone" does not take part in sync) and are not uploaded separately to Beary's servers. After you turn off automatic location, your current location is no longer read automatically; you can still add a place by searching manually, in which case the search terms and the coordinates of the selected place are sent to Apple to complete the place search and place-name display. You can also search for and add a place directly without granting location permission.

When automatic weather is on, weather is fetched automatically using the coordinates of the diary's place or your current location: latitude and longitude are rounded to 0.1° (a grid of about 11 kilometers) before being sent, and are sent via api.teddyhn.com to Open-Meteo, solely to return weather data. When no coordinates are available (for example, location is off, permission has not been granted, or reading the location fails), the weather request carries no coordinates and the server estimates the weather from the region of the requesting IP address. After you turn off automatic weather, weather requests are no longer sent automatically; you can still select the weather manually.

When you import a diary, the file is parsed on this device. Where an unknown format requires AI recognition, nothing is sent until you are logged in and have given your consent; the material is desensitised before sending, and only the file structure and a small number of truncated samples are sent, not the full diary text or photos. Desensitisation is automatic and cannot guarantee that the samples contain no identifiable information. Only after you confirm the recognition result is the import completed on this device.

When you use MCP to write a diary of your own accord, the text you submit is queued on the server and written to your diary when the App next opens; queued content is retained on the server until the App collects it or you revoke the key. MCP keys are created and deleted by you; please do not tell anyone your key. Without an unrevoked MCP key, the App does not fetch the MCP queue.

Speech-to-text is turned on by you: only after you actively choose cloud transcription and give your consent is the recording forwarded via Beary's servers to the transcription service (SiliconFlow) for processing, and the server does not store the recording; the transcribed text is cached on the server for 30 days so that the result can be retrieved if a retry is needed after a failure, and is deleted when that period ends. If you do not choose cloud transcription, recordings are not sent to the transcription service. Sync is separate: when you turn it on, recordings can still sync with eligible entries.

5. Permissions and your choices

Photos: only the photos you select are read, when you select images; your whole photo library is not read.

Location: automatic location is on by default, and your current location is read when you open a new diary editor; you can turn off automatic location in "Settings → Privacy", or revoke location permission in the system settings. After turning it off, you can still search for places manually, as described in Section 4.

Notifications: diary-writing reminders and other notifications are sent by this device. Refusing notification permission affects only the reminder feature.

Biometrics: used to unlock content on this device and not uploaded to a server.

Refusing an optional permission affects only the features that depend on it. Logging out does not delete the diaries on this device.

When you actively send feedback, the feedback text, any images or files you attach, and any diagnostic log you choose to attach are sent to Cubby and used only to handle your feedback; please do not include passwords, verification codes or login credentials that are still usable in your feedback.

6. Sharing of information and third-party services

We do not sell your personal information and do not provide your personal information to third parties for advertising or user profiling. The App contains no advertising and does not integrate third-party advertising tracking. Only where necessary to provide the service is your information processed by service providers, and it is not used for any other purpose. Where required by laws and regulations, we disclose information in accordance with the law.

Cloudflare — account, membership, device and login information, and access request information (IP address, request time, API path) — server hosting and storage, human verification (Turnstile), and email routing
Resend, Brevo, Sendflare — email address and email content — sending login verification codes and notification emails
Apple — Apple sign-in identifier; diaries and media synced when you turn on iCloud sync; location coordinates and place search terms; system diagnostic information — Sign in with Apple, iCloud sync, reverse geocoding and MapKit place search, App distribution, in-app purchases and system diagnostics
Google — Google sign-in identifier and email, and your name at a new account's first login — Google sign-in, only when you use Google sign-in
RevenueCat — account identifier, purchase and entitlement status — verifying Plus membership benefits
Open-Meteo — latitude and longitude rounded to 0.1° (relayed via api.teddyhn.com) — weather data
SiliconFlow — file structure and a small number of truncated samples during import recognition, and recordings you send when you choose to transcribe — recognising the field mapping of imported files, and speech-to-text

Different services may be located in different countries or regions. This privacy policy page itself loads no third-party scripts, fonts or analytics components.

7. Retention periods

Account information — for the duration of the account — deleted immediately after account deletion, as described in Section 8
Login verification code sending records — 2 hours — cleared on expiry
Access logs and IP addresses — used only for rate limiting and security protection — deleted when the protection window ends and not retained long-term
Administrative operation audit records — retained long-term — visible only to Cubby and not automatically cleared
Financial records — retained as required by laws and regulations — purchase and financial records are still retained after account deletion
Transcribed-text cache — 30 days — deleted on expiry, as described in Section 4
MCP queue content — retained until the App collects it or the key is revoked — deleted after collection or revocation
Feedback emails and attachments — for the period needed to handle the feedback — cleared under email retention rules after handling
Deletion records (tombstones) — retained long-term — containing only the diary identifier and deletion time, no text, so that all devices delete consistently

Login credentials are stored in the device keychain. Uninstalling the App should not be treated as all credentials having been deleted; when changing devices or no longer using the App, please first log out or delete your account on the settings page.

8. Your rights

You can view and modify your account information and diaries in the App; you can export a copy of your data yourself using the export feature, or contact hi@teddyhn.com to request one, and we will provide it in a commonly used format within 15 working days.

Account deletion: Settings → Account & Privacy → Delete account. After two confirmations and identity verification, tapping confirm-delete takes effect immediately: the account and the related information on the server are deleted in full and cannot be recovered. Deleting your account does not delete diaries already saved on this device; if you need to delete them, please delete them in the App, or uninstall the App and clear the local data. Cubby accounts cannot be deleted.

Logging out withdraws your login authorization; deleting your account withdraws all authorizations. If you believe our processing infringes your rights, you may complain to the cyberspace administration or industry and information technology authorities, or contact us to negotiate. After receiving your request, we will reply within 15 working days; identity verification requires only the necessary information proportionate to the risk of the request, and we will not ask you to provide your account password or a complete verification code.

9. Security

We reduce the risk of information leakage through access control, encrypted transmission and credential protection measures. Please keep your device and login verification codes safe, and keep an eye on the list of devices logged in to your account.

Where a security incident such as leakage, tampering with, or loss of personal information occurs or may occur, we will promptly take remedial measures, investigate the scope of the impact, and report to the competent authorities in accordance with the law. Where the law requires us to notify you, we will explain the relevant circumstances by email or in-app notification; where notifying individuals one by one is difficult, we will use announcements or other means in accordance with the law.

If you discover an information security issue relating to Beary, please contact hi@teddyhn.com, and please do not attach a password or verification code that is still usable to your report.

10. Protection of minors

Minors under the age of 14 who use the App should obtain the consent of a guardian. If a minor's information is found to have been improperly collected, the guardian should contact hi@teddyhn.com (stating their relationship to the minor), and we will delete the relevant information within 15 working days after verification. The App currently has no age verification mechanism.

11. Information we do not collect

Real name, national identity card number, telephone number, home address; contacts; bank card or other payment information; and location trails other than the diary places described in Section 4 (the App reads location only during use, as described in Section 4, and does not perform background location tracking).

12. Policy updates

This policy may be updated due to feature changes or legal requirements. Each version states its version number and effective date at the top of this page. When this policy changes, we will give notice by announcement in the App, stating the new version number, the effective date and the main changes, and the full text of the new version can be opened from the notice; for general wording corrections, only the version number, effective date and the change log below are updated. We archive old versions, which you can request by emailing hi@teddyhn.com. Continued use is deemed acceptance of the new policy; if you do not agree, please stop using the App and delete your account.

Change log: 2027-01-01: corrected how recordings, comments and annotations sync, distinguished device sync from cloud transcription, and clarified that personal settings and avatars do not sync with entries. These wording changes do not change what is synced. 2026-12-22: brand wording unified as Cubby (operator: Holden Lih); notice of policy and terms changes is now given by in-app announcement when the change is made, with no promise of 30 days in advance (the at-least-30-days notice for ceasing operation is unchanged); a pure guest does not request public announcements or remote configuration on cold start. 2026-12-20: the English version was published, the operator's name was unified as Holden Lih (Beary developer), and it was clarified that the UID is assigned automatically at registration and cannot be changed; 2026-12-19: the WebDAV and Dropbox sync descriptions were removed; on the same day, the Google sign-in and third-party service descriptions were added, and the version number, effective date and method of giving notice of changes were stated (this completed the description of existing features and did not add to the scope of collection or change the purposes of use); 2026-12-17: the location and weather descriptions were aligned with actual behavior (automatic location and automatic weather are on by default and can be turned off in Settings, and weather coordinates are rounded to 0.1°); 2026-12-13: avatars, custom emoji and diary comments moved to storage on the device, and the avatar was removed from the account information table; 2026-12-12: a speech-to-text description was added (recordings are forwarded via the server and transcribed text is cached for 30 days); 2026-12-12: rewritten for the local-first version, social-feature clauses were removed, and it was stated that media do not pass through the server; 2026-12-09: account deletion changed to immediate deletion; 2026-11-24: v2 rewritten in full.

13. Contact us

Email: hi@teddyhn.com

We will reply to your privacy-related inquiries within 15 working days.
"""

    static let termsEN = """
Terms of Use

Version: 2027-01-01 · Effective date: 1 January 2027 · Last updated: 1 January 2027

Introduction

Welcome to Beary (the "Service"). Beary is a local-first personal diary app operated by Cubby (operator: Holden Lih).

Please read these terms carefully before use. By using the Service, you are deemed to have read, understood and agreed to all of these terms. If you do not agree, please do not use the Service.

Chapter 1. Accounts

#### 1.1 Registration and login

You can write a diary without logging in, and diaries are stored on this device. Logging in is used for account and membership services.

Login methods include email verification code, Sign in with Apple, Google sign-in and Passkey. Ordinary user accounts have no password; the email verification code is a 6-digit number valid for 5 minutes. Only the App Store review demo account can log in with a password. By registering, you confirm that the email address is your own. Each email address corresponds to one unique account; the system automatically assigns a UID, and the UID cannot be changed.

Please do not tell anyone your verification code. Losses caused by leakage of a verification code are borne by you. The Service may refuse registration with an email address that is clearly temporary or disposable. Only one account can be logged in on a device at a time; the same account can be logged in on multiple devices of yours.

#### 1.2 Account security

If you discover anything abnormal about your account, please contact hi@teddyhn.com immediately. The Service has the right to require re-verification when it detects an abnormal login. Repeatedly entering a verification code incorrectly will result in temporary restriction.

#### 1.3 Account deletion

After logging in, you can delete your account yourself in the App (Settings → Account & Privacy). After two confirmations and identity verification, tapping confirm-delete takes effect immediately: the account and the related information on the server are deleted in full and cannot be recovered, and all devices are logged out. Deleting your account does not delete diaries already saved on this device. Purchase and financial records are retained as required by laws and regulations.

#### 1.4 Account suspension

The Service has the right to suspend an account in the following circumstances: registering by impersonating another person's email address; bulk registration or automated registration; maliciously attacking the Service or unlawfully obtaining other people's data. Suspension may be time-limited or permanent; during suspension, all devices will be forcibly logged out.

If you believe your account has been suspended in error, you may appeal by emailing hi@teddyhn.com, and we will reply within 15 working days.

Chapter 2. Diaries and data

#### 2.1 Local-first

Diary text, photos, videos, files and voice recordings are stored only on your device by default and do not pass through Beary's servers. Photos and videos are saved in their original form, with a maximum of 9 images per diary entry.

After you turn on sync, diaries, media, file attachments, drafts, diary books and their assignments, the trash and deletion records are synced in the way you choose: iCloud or local network (LAN). Content marked "Only on this phone" and text-edit snapshots are not synced. Comments, annotations and recordings can sync with eligible entries. Cloud transcription requires separate consent. Personal settings and avatars do not sync with entries. The availability of sync services depends on the relevant service providers and on your network and device status.

#### 2.2 Basic rules

There is no time limit on writing or editing a diary. A deleted diary goes to the trash, where it is kept for 30 days on the free plan and 90 days with Plus, and is then cleared. Favourites are private bookmarks visible only to you. Sharing as an image is generated and sent by you of your own accord; please check the content of the image before sending it.

The vault and locking control viewing on this device. Please keep your device and your means of unlocking it safe; forgetting your means of unlocking the device may make content impossible to view.

#### 2.3 Data backup

Local data depends on your device and the sync method you choose. Please turn on sync yourself or export backups regularly. The Service cannot recover data lost due to device damage or loss, accidental deletion, or a sync service failure.

#### 2.4 Responsibility for content

You bear full legal responsibility for the content you record and share. You must not use the Service to engage in activities that violate laws or regulations, and must not infringe the lawful rights and interests of others.

Chapter 3. Beary Plus

Plus is Beary's membership service, activated through Apple in-app purchases, in three tiers: monthly, yearly, and lifetime as a one-time payment. Actual prices and benefits are as shown on the Plus page in the App and on Apple's payment page; prices may differ by region or under promotional offers.

The monthly and yearly tiers are auto-renewing subscriptions: within 24 hours before expiry, Apple will automatically charge the next period's fee to your Apple ID and renew the subscription, at the renewal price shown on the Plus page and in Apple's notification. If you do not wish to renew, please cancel at least 24 hours before expiry: open iPhone "Settings → your Apple ID → Subscriptions → Beary Plus" to cancel, or use the manage-subscription entry on the Plus page in the App. After cancellation, Plus benefits remain available until the end of the current period, and the fee already paid for the current period is not refunded because of cancellation; refunds are handled under Apple's rules. After a subscription expires without renewal, Plus benefits stop, and saved diaries and media are not affected.

The lifetime tier is a one-time payment with no auto-renewal and does not expire monthly or yearly. It means that, for as long as the Beary service continues to operate, the account used for the purchase can use the Plus benefits listed on the Plus page at the time of purchase on a long-term basis. The lifetime tier follows the purchasing account; if that account is deleted, the lifetime tier ceases to have effect. It does not include new services that are charged for separately in the future, nor any charges you may incur for using iCloud or other third-party services. If Beary ceases operation or the Plus service is terminated, we will give notice in the App at least 30 days in advance; diaries already saved on your device are not affected, and refunds or compensation are handled under Apple's rules and in accordance with laws and regulations.

Chapter 4. Acceptable use

You must not carry out DDoS attacks, vulnerability scanning, SQL injection or other malicious acts against the Service; must not write crawlers to scrape in bulk (ordinary search engines excepted); must not register accounts in bulk; must not reverse-engineer the Service or attempt to obtain other people's data; and must not impersonate Cubby.

To keep the Service stable, the Service applies rate limiting, and exceeding the limits will result in temporary restriction. Violations are dealt with according to their seriousness: warning, rate limiting, temporary suspension, or permanent suspension.

Chapter 5. Disclaimer

The Service is provided "as is", with no guarantee of uninterrupted availability and no guarantee that it will be error-free. The Service has the right to carry out maintenance, upgrades and feature adjustments; changes will be announced in the App when they are made.

To the maximum extent permitted by law, the Service bears no responsibility for service interruptions caused by force majeure or third-party service failures; the Service bears no responsibility for indirect losses (including loss of profit and data loss); and its aggregate liability to pay compensation does not exceed the total fees you actually paid to the Service in the preceding 12 months. The exclusions and cap in this paragraph do not apply to liability arising from intentional misconduct or gross negligence.

Chapter 6. Intellectual property

The Service's domain name, design, code, copy and logo (except where otherwise agreed) belong to Cubby. They must not be copied, adapted or used for commercial purposes without permission.

The copyright in your diary content belongs to you. The Service processes relevant information only to the extent necessary to provide the features you use of your own accord, such as account, membership and sync relay, and does not acquire any authorization to display or use your diary content.

If a rights holder believes there is an infringement, please contact hi@teddyhn.com and we will deal with it promptly. An infringement complaint should include proof of rights, a link to the infringing content and contact details, and we will handle it within 15 working days.

Chapter 7. Changes to these terms

These terms may be updated due to feature adjustments or legal requirements. Each version states its version number and effective date at the top of this page. When these terms change, we will give notice by announcement in the App, stating the new version number, the effective date and the main changes, and the full text of the new version can be opened from the notice; for general wording corrections, only the version number, effective date and the change log below are updated. We archive old versions, which you can request by emailing hi@teddyhn.com. Continued use is deemed acceptance; if you do not agree, please stop using the Service and delete your account.

Change log: 2027-01-01: corrected how recordings, comments and annotations sync, distinguished device sync from cloud transcription, and clarified that personal settings and avatars do not sync with entries. These wording changes do not change what is synced. 2026-12-22: brand wording unified as Cubby (operator: Holden Lih); notice of policy and terms changes is now given by in-app announcement when the change is made, with no promise of 30 days in advance (the at-least-30-days notice for ceasing operation is unchanged); a pure guest does not request public announcements or remote configuration on cold start. 2026-12-20: the English version was published, the operator's name was unified as Holden Lih (Beary developer), an account-suspension appeal channel was added, the boundaries of the lifetime tier were completed, an exception for intentional misconduct and gross negligence was added to the liability cap, and it was clarified that the UID is assigned automatically at registration and cannot be changed; 2026-12-19: the WebDAV and Dropbox sync descriptions were removed, and the Plus auto-renewal, cancellation method and lifetime tier scope, and the version number, effective date and method of giving notice of changes, were stated (this completed the description of existing features and the Plus tiers); 2026-12-17: website clauses unrelated to the diary were removed, and the password exception for the review demo account was stated; 2026-12-12: rewritten for the local-first version, and social-feature clauses were removed; 2026-12-09: account deletion changed to immediate deletion; 2026-10-19: first version published.

Chapter 8. Dispute resolution

These terms are governed by the laws of the People's Republic of China. Disputes arising from these terms should be resolved by the parties through friendly negotiation; if negotiation fails, the dispute shall be submitted to the people's court at the operator's domicile for jurisdiction. If any provision of these terms is invalid, the validity of the other provisions is not affected.

Chapter 9. Contact details

Email: hi@teddyhn.com

General inquiries: we reply within 15 working days. For urgent security issues, please state this in the email subject line.
"""
}
