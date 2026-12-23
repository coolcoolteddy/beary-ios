#!/usr/bin/env python3
"""Periphery baseline 对比：旧账记在 tools/periphery-baseline.json，只拦新增。

用法: periphery-baseline.py <report.json> <baseline.json>
- baseline 为空/不存在（首跑）：把全部发现写成
  periphery-baseline-candidate.json（artifact），提示提交入仓，退出 0。
- baseline 非空：报告中出现 baseline 外的新发现 -> 列出并退出 1；
  baseline 中已消失的条目只提示（可顺手删，只减不增）。
发现键 = 文件路径 + 声明名 + 类型（不含行号，行号漂移不算新增）。
"""
import json
import os
import sys


def load_report(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    items = data if isinstance(data, list) else data.get("results", [])
    keys = set()
    for item in items:
        if not isinstance(item, dict):
            continue
        location = item.get("location") or item.get("path") or ""
        # location 形如 /abs/path/File.swift:12:3，去行列号并转相对路径
        parts = str(location).rsplit(":", 2)
        file_path = parts[0] if len(parts) == 3 and parts[1].isdigit() else str(location)
        cwd = os.getcwd()
        if file_path.startswith(cwd + "/"):
            file_path = file_path[len(cwd) + 1:]
        name = item.get("name") or ""
        kind = item.get("kind") or (item["hints"][0] if item.get("hints") else "")
        if name:
            keys.add(f"{file_path}|{kind}|{name}")
    return keys


def main():
    report_path, baseline_path = sys.argv[1], sys.argv[2]
    current = load_report(report_path)
    baseline = set()
    if os.path.exists(baseline_path):
        with open(baseline_path, encoding="utf-8") as f:
            baseline = set(json.load(f))

    if not baseline:
        candidate = sorted(current)
        with open("periphery-baseline-candidate.json", "w", encoding="utf-8") as f:
            json.dump(candidate, f, ensure_ascii=False, indent=1)
        print(f"首跑：{len(candidate)} 条发现已写 periphery-baseline-candidate.json，"
              f"下载 artifact 后提交为 {baseline_path} 入仓，之后只拦新增。")
        return 0

    new = sorted(current - baseline)
    gone = sorted(baseline - current)
    if gone:
        print(f"baseline 中 {len(gone)} 条已消失，可从 {baseline_path} 删除（只减不增）：")
        for key in gone:
            print(f"  - {key}")
    if new:
        print(f"新增死代码 {len(new)} 条（baseline 外）：")
        for key in new:
            print(f"  + {key}")
        return 1
    print(f"无新增死代码（当前 {len(current)} 条，baseline {len(baseline)} 条）。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
