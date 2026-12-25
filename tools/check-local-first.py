#!/usr/bin/env python3
"""纯本地守卫：只拦 PR diff 新增行里新引入的联网面，不扫存量。

口径见规范册《数据同步与远程配置规范 v3》§九。规则（任一命中 exit 1）：
  api     文件此前无 BearyAPI. 调用、新增行新引入，且同文件 diff 没加
          路线门（allowsBearyServerSync 等）、文件不在登记层。
  session 裸 URLSession/dataTask/URLRequest( 同口径（此前没有才拦）。
  host    新增硬编码 https:// 域名不在 ALLOWED_HOSTS。
  sdk     新增统计/崩溃 SDK import。
  extension BearyWidget/BearyWatch/BearyWatchWidget/
          BearyShareExtension 新增任何联网调用（只读本地快照/
          配对通信/分享入箱，无直连例外；确属例外走 allow+登记）。
  system-net 新引入系统联网面（地理编码/地图搜索/内购/CloudKit/
          裸连接/WKWebView/AVPlayer/AsyncImage/Data(contentsOf:)/
          MusicKit/ShazamKit 等），登记层与已登记 token 例外之外
          新出现即拦；按 token 判新旧，文件已有别的系统面不豁免新面。
  weather 新增 isAutomatic: false（绕过自动天气开关闸）只许在
          编辑器手动重试入口 BearyComposerToolbar.swift。
行尾 `// local-first: allow <理由>` 单行放行，理由必填，
且须同步登记规范册例外清单。

覆盖 ios/App/ 下全部生产 Swift target（App/BearyWidget/BearyWatch/
BearyWatchWidget/BearyShareExtension；测试 target 与 CapApp-SPM 不扫）。
每次增量/diff-file 运行先跑内置自测（构造 diff 钉住覆盖面），
自测红 exit 2，不冒充通过。

用法：
  python3 tools/check-local-first.py [--base <ref>] [repo-root]
  python3 tools/check-local-first.py --self-test
  python3 tools/check-local-first.py --diff-file <file> [repo-root]
      读现成 diff；无 base 时按「文件此前无联网」从严（测试/本地预检用，
      存量文件误报时改用 --base）。
  python3 tools/check-local-first.py --full [repo-root]
      存量盘点：打印含 BearyAPI./URLSession 的文件数与清单，恒 exit 0。
退出码：0 通过；1 新增违规；2 用法/取 diff 失败。
"""
import argparse
import pathlib
import re
import subprocess
import sys

# 登记层：API 定义、同步 transport、例外功能（规范册例外表内）。
#
# 联网例外登记（与规范册例外表同源，改一处须同步另一处）：
# - 许愿墙 BearyWishWallAPI（2026-12-20 补登记，入口 #3973 恢复）：
#   为何联网：公开功能建议＋投票，与网页版共用服务端列表，天然联网，
#   本地无从替代。发什么：匿名设备 UUID（Keychain 存、只认匿名票）、
#   用户自填的标题／补充说明、投票值，到 teddyhn.com
#   /beary/api/wishes 三端点；匿名 ephemeral 会话，不带账号 cookie，
#   不发日记／账号信息。断网降级：15 秒超时不死等，列表失败空态＋
#   重试（已有列表保留＋toast），发愿失败行内提示且输入保留，投票
#   失败回滚＋toast。远程关停：config disabled_features 含 wishwall
#   时入口不打开、API perform 收口停发（.disabled）；config 7 天
#   新鲜期失效放行，游客从未拉到 config 时开关不生效（靠服务端
#   关端点兜底，游客拉公告 #3976 落地后收窄）。白名单只登记直连
#   URLSession 的 BearyWishWallAPI 一个文件；DeviceID／VC／Form／
#   Cell 只调 API、不直连，不登记，将来直连须逐文件补登记。
REGISTERED_PREFIXES = (
    "ios/App/App/BearyAPI",
    "ios/App/App/BearyMCP",
    "ios/App/App/BearyWishWallAPI",
    "ios/App/App/BearyVoice",
    "ios/App/App/BearyCloudKit",
    "ios/App/App/BearyLAN",
    "ios/App/App/BearySyncTransport",
    "ios/App/App/BearySyncRouting",
    "ios/App/App/SessionManager",
    "ios/App/App/BearySettingsAccountAPI",
    "ios/App/App/BearyProfileAPI",
    "ios/App/App/BearyAnnouncementCenter",
    "ios/App/App/BearyForceUpdate",
    "ios/App/App/BearyLegalServerText",
    "ios/App/App/BearyDiaryImportAnalyze",
    "ios/App/App/BearyNativeConnectivity",
    "ios/App/App/BearyPlusBenefitsConfig",
)
ALLOWED_HOSTS = {
    "teddyhn.com", "api.teddyhn.com", "hibeary.me",
    # open-meteo 已移除（16 一般8）：天气走自有 Worker，
    # 预授权直连域名只会给将来直连开绿灯。
    "apple.com", "www.apple.com", "apps.apple.com", "testflight.apple.com",
    "itunes.apple.com",  # 选歌目录搜索，登记见 docs/local-first.md
    "icloud.com",
}
GATE_TOKENS = ("allowsBearyServerSync",
               "allowsServerSync")
API_RE = re.compile(r"\bBearyAPI\s*\.")
SESSION_RE = re.compile(r"\bURLSession\b|\.dataTask\b|\bURLRequest\s*\(")
HOST_RE = re.compile(r"https?://([A-Za-z0-9.-]+)")
SDK_RE = re.compile(
    r"^\s*import\s+(Firebase\w*|Amplitude\w*|Mixpanel\w*|Sentry\w*|"
    r"PostHog\w*|Crashlytics\w*|Bugsnag\w*|Segment\w*|AppsFlyer\w*|"
    r"Adjust\w*|OneSignal\w*)\b")
# 系统联网面（16 一般8 + 专家 C 组扩面）：新引入地理编码/地图搜索/
# 内购/CloudKit/裸连接，及 WKWebView/SFSafariViewController（网页）、
# AVPlayer/AVURLAsset（远程媒体）、AsyncImage（远程图）、
# Data/String/NSData(contentsOf:)（同步拉 URL）、MusicKit 系
# （MusicCatalog*/ApplicationMusicPlayer/MusicAuthorization）、
# ShazamKit 系（SHSession/SHSignature）同样是外发面，登记层外新
# 出现即拦。本地文件用途的 AVPlayer/Data(contentsOf:) 也走
# allow+登记，不靠守卫猜 URL 来源。
SYSTEM_NET_RE = re.compile(
    r"\b(CLGeocoder|MKLocalSearch|Purchases|CKContainer|NWConnection|"
    r"WKWebView\w*|SFSafariViewController|AVPlayer\w*|AVQueuePlayer|AVURLAsset|AsyncImage|"
    r"MusicKit|MusicCatalog\w*|ApplicationMusicPlayer|MusicAuthorization|"
    r"ShazamKit|SHSession|SHSignature)\b"
    r"|\b(?:Data|String|NSData)\s*\(\s*contentsOf\s*:")
# 已登记的系统联网 token 例外（文件 -> token 集，与 docs/local-first.md
# 同源）：只豁免登记的 token 本身，不整文件放行。选歌听歌识曲
# ShazamKit 已登记；MusicKit 当前未接入（BearySong 注释明示目录
# 搜索走 itunes 登记例外），接入时先登记再加 token，不预授权。
SYSTEM_NET_REGISTERED = {
    "ios/App/App/BearySong.swift": {"ShazamKit", "SHSession", "SHSignature"},
}
# 数据驱动 URL（16 主要3 教训）：videoUrl/posterUrl 直拼
# URL(string:) 是同步数据直连任意 host，须过 allowedMediaURL。
DATA_URL_RE = re.compile(r"URL\(string:\s*[^)]*(videoUrl|videoPosterUrl)")
ALLOW_RE = re.compile(r"//\s*local-first:\s*allow\s+\S")
# 天气纵深闸（08-N4）：fetchLocalWeather 默认 isAutomatic: true，
# 开关关时取数层不外发；传 false 等于绕闸，只许用户当次明确
# 动作的编辑器手动重试入口，其余新增一律拦（allow 标记不放行）。
WEATHER_MANUAL_RE = re.compile(r"\bisAutomatic\s*:\s*false\b")
WEATHER_MANUAL_ALLOWED = "ios/App/App/BearyComposerToolbar.swift"


# 生产 Swift target 全集（测试 target BearyCoreTests/
# BearyScreenshotTests 与 CapApp-SPM 不扫）：新 target 出现时
# 先加这里，自测钉住每一处都报红，防闸门覆盖面再漏。
SWIFT_TARGET_DIRS = (
    "ios/App/App/",
    "ios/App/BearyWidget/",
    "ios/App/BearyWatch/",
    "ios/App/BearyWatchWidget/",
    "ios/App/BearyShareExtension/",
)
EXTENSION_DIRS = SWIFT_TARGET_DIRS[1:]


def is_swift(path):
    return path.endswith(".swift") and path.startswith(SWIFT_TARGET_DIRS)


def strip_comment(line):
    # 粗剥 // 行注释（字符串里的 // 可能误剥，宁漏勿炸；allow 标记先查原文）。
    out, in_str, i = [], False, 0
    while i < len(line):
        ch = line[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < len(line):
                out.append(line[i + 1]); i += 2; continue
            if ch == '"':
                in_str = False
            i += 1; continue
        if ch == '"':
            in_str = True; out.append(ch); i += 1; continue
        if ch == "/" and i + 1 < len(line) and line[i + 1] == "/":
            break
        out.append(ch); i += 1
    return "".join(out)


def parse_diff(text):
    """返回 {path: [(lineno, raw_added_line), ...]}"""
    files, cur, lineno = {}, None, 0
    for line in text.splitlines():
        if line.startswith("+++ b/"):
            cur = line[6:]; files.setdefault(cur, [])
        elif line.startswith("@@"):
            m = re.search(r"\+(\d+)", line)
            lineno = int(m.group(1)) if m else 0
        elif line.startswith("+") and not line.startswith("+++"):
            if cur:
                files[cur].append((lineno, line[1:]))
            lineno += 1
        elif line.startswith("-"):
            pass
        elif line.startswith(" "):
            lineno += 1
    return files


def base_content(root, base, path):
    if not base:
        return None
    r = subprocess.run(["git", "-C", str(root), "show", f"{base}:{path}"],
                       capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None


def check(files, root, base):
    problems = []
    for path, added in sorted(files.items()):
        if not is_swift(path) or not added:
            continue
        registered = path.startswith(REGISTERED_PREFIXES)
        extension = path.startswith(EXTENSION_DIRS)
        # 路线门只豁免其附近（±30 行）的联网行（16 一般8）：
        # 此前同文件 diff 任意处加门即整文件豁免，门与调用
        # 毫无关系也能放行。
        gate_lines = [lineno for lineno, raw in added
                      if any(tok in raw for tok in GATE_TOKENS)]
        old = base_content(root, base, path)
        had_api = bool(old and API_RE.search(old))
        had_session = bool(old and SESSION_RE.search(old))
        for lineno, raw in added:
            if (path != WEATHER_MANUAL_ALLOWED
                    and WEATHER_MANUAL_RE.search(strip_comment(raw))):
                problems.append((path, lineno, "weather",
                                 "isAutomatic: false 绕过自动天气开关闸："
                                 "自动路径走默认 true，只有用户当次明确"
                                 "动作（如点重试 chip）才可传 false，且"
                                 "只许在 BearyComposerToolbar.swift",
                                 raw.strip()))
                continue
            if ALLOW_RE.search(raw):
                continue
            code = strip_comment(raw)
            if not code.strip():
                continue
            def report(rule, hint):
                problems.append((path, lineno, rule, hint, raw.strip()))
            if SDK_RE.search(code):
                report("sdk", "新增统计/崩溃 SDK：保持无统计 SDK，引入前登记规范册例外清单")
                continue
            hosts = [h for h in HOST_RE.findall(code)
                     if h not in ALLOWED_HOSTS and not h.endswith(".teddyhn.com")]
            if hosts and not (old and all(h in old for h in hosts)):
                report("host", f"新增外发域名 {hosts[0]} 不在允许名单：先登记规范册例外清单")
                continue
            if extension and (API_RE.search(code) or SESSION_RE.search(code)):
                report("extension-net",
                       "扩展 target 只读本地快照/配对通信/分享入箱，不许直连联网："
                       "确属例外先登记 docs/local-first.md 再加 allow 理由")
                continue
            if not registered:
                # 按 token 判新旧：文件此前已有别的系统面，不豁免新面；
                # 同 token 此前已有（如选歌 SHSession）或已登记 token 不拦。
                new_tokens = {"contentsOf:" if "contentsOf" in m.group(0)
                              else m.group(0)
                              for m in SYSTEM_NET_RE.finditer(code)}
                new_tokens -= SYSTEM_NET_REGISTERED.get(path, set())
                if old:
                    new_tokens = {t for t in new_tokens if t not in old}
                if new_tokens:
                    report("system-net",
                           f"新引入系统联网面 {sorted(new_tokens)[0]}："
                           "先登记 docs/local-first.md 例外清单")
                    continue
            if DATA_URL_RE.search(code):
                report("data-url", "数据驱动媒体 URL 须过 BearyImageURLs.allowedMediaURL 白名单")
                continue
            gate_near = any(abs(lineno - g) <= 30 for g in gate_lines)
            if registered or gate_near:
                continue
            if API_RE.search(code) and not had_api:
                report("api", "新文件/新面直连 BearyAPI：先过 allowsBearyServerSync 路线门，"
                              "或登记规范册例外清单")
            elif SESSION_RE.search(code) and not had_session:
                report("session", "新引入裸 URLSession：走登记层/路线门，"
                                  "或登记规范册例外清单")
    return problems


def full_inventory(root):
    api_files, session_files = [], []
    for sub in (d.rstrip("/") for d in SWIFT_TARGET_DIRS):
        d = root / sub
        if not d.is_dir():
            continue
        for p in sorted(d.glob("*.swift")):
            text = p.read_text(errors="ignore")
            rel = str(p.relative_to(root))
            if API_RE.search(text):
                api_files.append(rel)
            if SESSION_RE.search(text):
                session_files.append(rel)
    print(f"local-first 存量盘点：含 BearyAPI. 的文件 {len(api_files)} 个，"
          f"含裸 URLSession/dataTask/URLRequest 的文件 {len(session_files)} 个。")
    for rel in session_files:
        print(f"  session {rel}")
    return 0


def _diff(path, *lines):
    body = "\n".join("+" + ln for ln in lines)
    return f"+++ b/{path}\n@@ -0,0 +1,{len(lines)} @@\n{body}\n"


def self_test():
    """构造 diff 钉住覆盖面：扩展 target 新增联网须红、合规须放行。

    返回失败清单（空=通过）。纯内存，不读仓库文件。
    """
    root = pathlib.Path(".")
    red = [
        ("ios/App/BearyWatch/BearyWatchApp.swift",
         "let s = URLSession.shared"),
        ("ios/App/BearyWatchWidget/BearyWatchComplication.swift",
         "let v = WKWebView()"),
        ("ios/App/BearyShareExtension/ShareViewController.swift",
         "let d = try Data(contentsOf: url)"),
        ("ios/App/BearyWidget/BearyWidget.swift",
         "AsyncImage(url: url)"),
        ("ios/App/App/BearyNewThing.swift",
         "let p = AVPlayer(url: url)"),
        ("ios/App/App/BearyNewThing.swift",
         "import MusicKit"),
        ("ios/App/App/BearyNewThing.swift",
         "let item = AVPlayerItem(url: url)"),
        ("ios/App/BearyWatch/BearyWatchApp.swift",
         'let u = "https://evil.example.com/x"'),
    ]
    green = [
        ("ios/App/BearyWatch/BearyWatchApp.swift",
         'Text("watch.history")'),
        ("ios/App/App/BearySong.swift",
         "let session = SHSession()"),
        ("ios/App/BearyCoreTests/BearyCoreTests.swift",
         "let s = URLSession.shared"),
        ("ios/App/BearyShareExtension/ShareViewController.swift",
         "let s = URLSession.shared // local-first: allow 自测登记占位"),
    ]
    failures = []
    for path, line in red:
        if not check(parse_diff(_diff(path, line)), root, None):
            failures.append(f"应红未红 {path}: {line}")
    for path, line in green:
        got = check(parse_diff(_diff(path, line)), root, None)
        if got:
            failures.append(f"应放行被拦 {path}: {line} -> {got}")
    return failures


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default=None)
    ap.add_argument("--diff-file", default=None)
    ap.add_argument("--full", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("root", nargs="?", default=".")
    args = ap.parse_args()
    root = pathlib.Path(args.root)
    if args.self_test:
        failures = self_test()
        if failures:
            print("local-first 守卫自测失败：")
            for line in failures:
                print(f"  {line}")
            return 2
        print("local-first 守卫自测通过：扩展 target 新增联网报红、合规放行。")
        return 0
    if args.full:
        return full_inventory(root)
    failures = self_test()
    if failures:
        print("local-first 守卫自测失败，守卫本身不可信，先修守卫：",
              file=sys.stderr)
        for line in failures:
            print(f"  {line}", file=sys.stderr)
        return 2
    if args.diff_file:
        p = pathlib.Path(args.diff_file)
        if not p.is_file():
            print(f"找不到 diff 文件：{p}", file=sys.stderr); return 2
        text, base = p.read_text(errors="ignore"), args.base
    else:
        base = args.base or "origin/main"
        r = subprocess.run(
            ["git", "-C", str(root), "diff", "-U0", f"{base}...HEAD", "--"]
            + [d + "*.swift" for d in SWIFT_TARGET_DIRS],
            capture_output=True, text=True)
        if r.returncode > 1:
            print(f"取 diff 失败（base={base}）：{r.stderr[:200]}", file=sys.stderr)
            return 2
        text = r.stdout
    problems = check(parse_diff(text), root, base)
    if problems:
        print(f"local-first 守卫失败：{len(problems)} 处新增联网面未登记：")
        for path, lineno, rule, hint, raw in problems:
            print(f"  {path}:{lineno} [{rule}] {hint}\n    {raw}")
        print("口径见规范册《数据同步与远程配置规范 v3》§九；确属例外时登记例外清单，"
              "行尾加 // local-first: allow <理由>。")
        return 1
    print("local-first 守卫通过：新增行没有未登记的联网面。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
