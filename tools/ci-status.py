#!/usr/bin/env python3
"""CI 队列状态与合入调度检查（2026-12-23 CI 优化第 2/3/5 项）。

只读：列 open PR（草稿不占 Mac）、每个 PR 头 SHA 上 iOS build 的最新结论、
当前 in_progress/queued 的 run 数，并给出调度建议：
- 同一 SHA 已有 success 或在跑 -> 复用/等，不手动重跑（第 5 项）；
- cancelled 且无 runner 接单迹象 -> 容量取消，可单 job 重跑一次；
- failure -> 真红，先修，不重跑碰运气；
- Ready 的 PR 按 4-8 支同主题组批、只测批尾集成树（第 2 项），
  main 验证优先，繁忙时不启动全量截图（第 3 项）。

用法：python3 tools/ci-status.py [--repo owner/name]
依赖：gh CLI 已登录。只读，不改任何状态。
"""
import argparse
import json
import subprocess
import sys


def gh(*args):
    out = subprocess.run(["gh", *args], capture_output=True, text=True)
    if out.returncode != 0:
        print(f"gh {' '.join(args)} 失败：{out.stderr.strip()}", file=sys.stderr)
        sys.exit(1)
    return out.stdout


def gh_json(*args):
    return json.loads(gh(*args) or "null")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default="coolcoolteddy/beary-ios")
    args = ap.parse_args()
    repo = args.repo

    prs = gh_json("pr", "list", "--repo", repo, "--state", "open", "--limit", "50",
                  "--json", "number,title,headRefName,headRefOid,isDraft")
    running = gh_json("api", f"repos/{repo}/actions/runs?per_page=50&status=in_progress",
                      "--jq", "[.workflow_runs[] | {name, branch: .head_branch, event}]")
    queued = gh_json("api", f"repos/{repo}/actions/runs?per_page=50&status=queued",
                     "--jq", "[.workflow_runs[] | {name, branch: .head_branch, event}]")
    print(f"在跑 {len(running)} 个 run，排队 {len(queued)} 个 run（并发上限 5 台 Mac）")
    for r in running:
        print(f"  跑：{r['name']} · {r['branch']} · {r['event']}")
    for r in queued:
        print(f"  队：{r['name']} · {r['branch']} · {r['event']}")
    shots = [r for r in running + queued if "screenshot" in r["name"].lower()]
    if shots and queued:
        print("  注意：有截图 run 在抢机器且已有排队——繁忙时不启动全量截图，"
              "改按页跑（screenshots workflow 的 tests 输入）。")

    ready = []
    print(f"\nopen PR {len(prs)} 支：")
    for pr in prs:
        sha = pr["headRefOid"]
        runs = gh_json(
            "api", f"repos/{repo}/actions/runs?head_sha={sha}&per_page=10",
            "--jq", "[.workflow_runs[] | select(.name == \"iOS build\") | "
                    "{status, conclusion, event, id}][0]")
        if pr["isDraft"]:
            verdict = "草稿：只跑 Linux lint，不占 Mac；Ready 后才编译"
        elif not runs:
            verdict = "头 SHA 无 iOS build run（冲突/纯文档/未触发）——先查原因，不盲目重跑"
            ready.append(pr)
        elif runs["status"] in ("queued", "in_progress"):
            verdict = f"同 SHA 已在{ '排队' if runs['status']=='queued' else '跑'}（run {runs['id']}），等它，不重跑"
            ready.append(pr)
        elif runs["conclusion"] == "success":
            verdict = f"同 SHA 已绿（run {runs['id']}），复用结果，不重跑"
            ready.append(pr)
        elif runs["conclusion"] == "cancelled":
            verdict = f"同 SHA 被取消（run {runs['id']}）：核 jobs 是否 0 步未接单，容量取消才单 job 重跑一次"
            ready.append(pr)
        else:
            verdict = f"同 SHA 真红（{runs['conclusion']}，run {runs['id']}），先修再推新提交"
        print(f"  #{pr['number']} {'[草稿] ' if pr['isDraft'] else ''}{pr['title'][:48]}")
        print(f"      {pr['headRefName']} @ {sha[:8]} — {verdict}")

    if ready:
        print(f"\n可组批 {len(ready)} 支：按同主题 4-8 支一批、堆叠拼链、只推批尾测集成树，"
              "批末只验一次 main（tree SHA 全等才落地）。不要逐支更新 base 反复重跑。")
    print("\n调度顺序：main 验证 > 批尾预跑 > 单支 PR > 按页截图 > 全量截图（仅每晚 22:30）。")


if __name__ == "__main__":
    main()
