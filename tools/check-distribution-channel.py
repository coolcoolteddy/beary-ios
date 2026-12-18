#!/usr/bin/env python3
"""发版渠道断言：防 beta 包误发商店、商店包误带 beta（2026-12-19 Li 定）。

渠道口径：Info.plist 的 BearyDistributionChannel 由构建设置
BEARY_DISTRIBUTION_CHANNEL 注入，不手改 plist。pbxproj 里 App target
Debug/Release 默认 beta（本地/模拟器/侧载）；codemagic ios-appstore
archive 时命令行注入 appstore。appstore 指 App Store 分发链路，
含经 ASC 上传的 TestFlight 包（同一构建先 TF 后商店、二进制不变）。

两种模式：
  产物断言（硬门，打包后/上传前跑）：
    python3 tools/check-distribution-channel.py --ipa <包.ipa> --expect appstore
    python3 tools/check-distribution-channel.py --ipa <包.ipa> --expect beta
    python3 tools/check-distribution-channel.py --app <App.app> --expect beta
    python3 tools/check-distribution-channel.py --plist <Info.plist> --expect beta
    读产物 Info.plist 的渠道与 --expect 精确比对；缺键、空值、变量未展开
    （仍是 $(...)）或不符都 exit 1。--plist 只给已展开的产物 plist，
    不要拿源码 Info.plist（变量形式）来比。
  源码断言（PR CI 经 tools/beary-lint.sh 链式调用；也可手动跑）：
    python3 tools/check-distribution-channel.py [--base <ref>] [repo-root]
    python3 tools/check-distribution-channel.py --diff-file <file> [repo-root]
    python3 tools/check-distribution-channel.py --full [repo-root]
    校验接线没被改坏：源码 Info.plist 是变量注入、pbxproj 里
    BEARY_DISTRIBUTION_CHANNEL 两处默认均为 beta、codemagic.yaml 的
    ios-appstore 注入 appstore 且两条打包线都带产物断言。
    --base/--diff-file 只为与 beary-lint 接口对齐，接线校验本身恒跑
    （成本低）；root 下没有仓库文件时跳过（本地拿 diff 预检的场景），
    CI checkout 里文件必在、恒查。--full 只打印现状、恒 exit 0。
退出码：0 通过；1 断言不符；2 用法/读文件失败。
"""
import argparse
import pathlib
import plistlib
import re
import sys
import zipfile

CHANNEL_KEY = "BearyDistributionChannel"
SETTING = "BEARY_DISTRIBUTION_CHANNEL"
PLIST_REL = "ios/App/App/Info.plist"
PBXPROJ_REL = "ios/App/App.xcodeproj/project.pbxproj"
CODEMAGIC_REL = "codemagic.yaml"


def fail(msg):
    print(f"渠道断言失败：{msg}")
    return 1


def channel_of_plist_bytes(raw, where):
    try:
        info = plistlib.loads(raw)
    except Exception as e:
        print(f"渠道断言失败：{where} 的 Info.plist 解析不了（{e}）")
        return None
    return info.get(CHANNEL_KEY)


def check_artifact(kind, path, expect):
    p = pathlib.Path(path)
    if not p.exists():
        print(f"渠道断言失败：找不到 {path}")
        return 2
    if kind == "ipa":
        try:
            with zipfile.ZipFile(p) as z:
                # 只认顶层 Payload/<App>.app/Info.plist，排除 PlugIns/Watch
                # 等嵌套包；顶层匹配不唯一即失败，不猜。
                names = [n for n in z.namelist()
                         if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
                if len(names) != 1:
                    return fail(f"{path} 里顶层 App 的 Info.plist 有 "
                                f"{len(names)} 个（应为 1 个）：{names}")
                raw = z.read(names[0])
        except zipfile.BadZipFile:
            print(f"渠道断言失败：{path} 不是合法 IPA（zip）")
            return 2
        where = f"{path}!{names[0]}"
    elif kind == "app":
        plist_path = p / "Info.plist"
        if not plist_path.is_file():
            print(f"渠道断言失败：{plist_path} 不存在")
            return 2
        raw = plist_path.read_bytes()
        where = str(plist_path)
    else:  # plist
        raw = p.read_bytes()
        where = str(p)
    channel = channel_of_plist_bytes(raw, where)
    if channel is None:
        return fail(f"{where} 没有 {CHANNEL_KEY} 键")
    if not isinstance(channel, str) or not channel.strip():
        return fail(f"{where} 的 {CHANNEL_KEY} 为空或非字符串：{channel!r}")
    if "$(" in channel:
        return fail(f"{where} 的 {CHANNEL_KEY} 变量未展开：{channel!r}，"
                    f"构建设置 {SETTING} 没注入")
    if channel != expect:
        return fail(f"{where} 的渠道是 {channel!r}，期望 {expect!r}。"
                    f"商店包必须经 codemagic ios-appstore 打（自动注入 "
                    f"appstore），不要手改 Info.plist")
    print(f"渠道断言通过：{where} 的 {CHANNEL_KEY}={channel}")
    return 0


def check_source(root, full):
    root = pathlib.Path(root)
    plist_path = root / PLIST_REL
    if not plist_path.is_file():
        print(f"渠道源码断言跳过：{plist_path} 不在（非仓库根目录预检）")
        return 0
    problems = []

    channel = channel_of_plist_bytes(plist_path.read_bytes(), PLIST_REL)
    if channel != f"$({SETTING})":
        problems.append(
            f"{PLIST_REL} 的 {CHANNEL_KEY} 是 {channel!r}，应为变量注入 "
            f"$({SETTING})，不许硬编码 beta/appstore")

    pbx_path = root / PBXPROJ_REL
    if not pbx_path.is_file():
        problems.append(f"找不到 {PBXPROJ_REL}")
    else:
        values = re.findall(rf"\b{SETTING}\s*=\s*([A-Za-z0-9_]+)\s*;",
                            pbx_path.read_text(errors="ignore"))
        if values != ["beta", "beta"]:
            problems.append(
                f"{PBXPROJ_REL} 里 {SETTING} 赋值是 {values}，应为 App "
                f"target Debug/Release 两处默认 beta（appstore 只许 "
                f"codemagic ios-appstore 命令行注入）；配置结构确要变时"
                f"同步改本脚本")

    cm_path = root / CODEMAGIC_REL
    if not cm_path.is_file():
        problems.append(f"找不到 {CODEMAGIC_REL}")
    else:
        cm = cm_path.read_text(errors="ignore")
        for marker, what in (
            (f"{SETTING}=appstore", "ios-appstore archive 注入 appstore"),
            ("--expect appstore", "ios-appstore 打包后产物断言"),
            ("--expect beta", "ios-sideload 打包后产物断言"),
        ):
            if marker not in cm:
                problems.append(f"{CODEMAGIC_REL} 缺「{what}」（{marker}）")

    if full:
        if problems:
            print("渠道接线现状（--full 只盘点不拦）：")
            for prob in problems:
                print(f"  - {prob}")
        else:
            print("渠道接线现状：Info.plist 变量注入、pbxproj 默认 beta、"
                  "codemagic 注入与断言齐全。")
        return 0
    if problems:
        for prob in problems:
            print(f"渠道断言失败：{prob}")
        return 1
    print("渠道源码断言通过：注入与打包断言接线齐全。")
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ipa")
    ap.add_argument("--app")
    ap.add_argument("--plist")
    ap.add_argument("--expect", choices=["beta", "appstore"])
    ap.add_argument("--base", default=None)
    ap.add_argument("--diff-file", default=None)
    ap.add_argument("--full", action="store_true")
    ap.add_argument("root", nargs="?", default=".")
    args = ap.parse_args()

    kinds = [(k, getattr(args, k)) for k in ("ipa", "app", "plist")
             if getattr(args, k)]
    if kinds:
        if len(kinds) > 1 or not args.expect:
            print("用法：--ipa/--app/--plist 三选一，且必须带 "
                  "--expect beta|appstore", file=sys.stderr)
            return 2
        return check_artifact(kinds[0][0], kinds[0][1], args.expect)
    if args.expect:
        print("--expect 只与 --ipa/--app/--plist 同用", file=sys.stderr)
        return 2
    return check_source(args.root, args.full)


if __name__ == "__main__":
    sys.exit(main())
