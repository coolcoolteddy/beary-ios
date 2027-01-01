#!/usr/bin/env python3
"""批末手动清单。只打印 JSON，不调用 Git、Xcode 或模拟器。
例：python3 scripts/beary-manual-preview.py ios/App/App/BearyTimelineCell.swift
仅列 Debug 模拟器的合成截图。partial 或 unmapped 均返回 1。
空 only_testing 必须停止，不能省略过滤参数运行全套。
"""
import argparse
import json

ROOT = "ios/App/App/"
PREFIX = "-only-testing:BearyScreenshotTests/BearyScreenshotTests/"
# Each group lists a screenshot scope, gaps, seeded methods and exact file stems.
GROUPS = [
    ("时间线首屏，默认、深色和 AX3", "滚动、日期切换、抽屉和批量操作",
     ("test01Timeline", "test47TimelineDark", "test49TimelineAX3"),
     ("BearyTimelineViewController", "BearyTimelineView", "BearyTimelineCell",
      "BearyTimelineHeader", "BearyTimelineSections", "BearyTimelineTableView")),
    ("时间线抽屉展开", "抽屉内操作、跳转和过渡动画",
     ("test40TimelineDrawer",), ("BearyTimelineDrawerViewController", "BearyChromeDrawer")),
    ("合成日记详情首屏", "编辑、评论、附件操作及其他内容组合",
     ("test05Detail",), ("BearyDetailViewController", "BearyDetailViewControllerLayout",
                         "BearyDetailViewControllerRender")),
    ("设置首页首屏", "其他身份状态、滚动、子页、弹窗及共享控件的其他用法",
     ("test13Settings",), ("BearySettingsViewController", "BearySettingsViewControllerLayout",
                           "BearySettingsViewControllerActions", "BearySettingsUI")),
    ("同步设置首屏", "删除弹窗、授权、传输及错误状态",
     ("test41SettingsSync",), ("BearySyncSettingsViewController",)),
    ("编辑器设置首屏", "开关交互、登录设备页、其他子页和共享布局",
     ("test61SettingsEditor",), ("BearySettingsSubpages",)),
    ("回收站首屏", "恢复、选择及删除流程",
     ("test15Trash",), ("BearyTrashViewController", "BearyTrashViewControllerBuild",
                        "BearyTrashViewControllerRender")),
    ("草稿箱首屏", "拖动、继续编辑和删除",
     ("test17DraftBox",), ("BearyDraftBoxViewController", "BearyDraftBoxViewControllerLayout",
                           "BearyDraftBoxViewControllerRender")),
    ("个人页年度回顾 Fancy 合成首屏", "季节入口、滚动及旧年报",
     ("test25YearReview",), ("BearyYearReviewFancyViewController",)),
    ("Plus 权益目录首屏", "滚动、购买及其他权益状态",
     ("test29PlusBenefits",), ("BearyPlusBenefitsViewController",)),
    ("标签选择器首屏", "搜索、选择、创建及确认",
     ("test35TagPicker",), ("BearyTagPickerViewController",)),
    ("景深探针的 35 个日期画面", "今天纸张、拖拽、动效和真实日期切换",
     ("testTodayLocalScenery",), ("QuietLandscape",)),
]
BY_PATH = {ROOT + stem + ".swift": (scope, missing, cases)
           for scope, missing, cases, stems in GROUPS for stem in stems}
# d2aa6b33: restrict layers to the probe's expected names. No wildcard for new PNGs.
for asset in """
manifest.json paper.png
1_1-snow.png 1_1-cottage.png 1_1-drift.png 2_2-bay.png
2_2-town.png 2_2-terrace.png 3_3-rain.png 3_3-bridge.png
3_3-willow.png 4_4-sky.png 4_4-beach.png 4_4-basalt.png
5_2-hills.png 5_2-river.png 5_2-bamboo.png 5_2-wood.png
5_2-mugwort.png 5_2-plate.png 6_6-wall.png 6_6-patio.png
6_6-arch.png 7_7-trees.png 7_7-field.png 7_7-plane.png
8_8-snow.png 8_8-pine.png 8_8-bowl.png 9_9-wall.png
9_9-flowers.png 9_9-vine.png 10_10-sky.png 10_10-lake.png
10_10-lamps.png 11_11-sky.png 11_11-climb.png 11_11-mums.png
12_12-sky.png 12_12-lake.png 12_12-bamboo.png 13_13-sky.png
13_13-skyline-road.png 13_13-station.png 14_14-hills.png 14_14-canal.png
14_14-boat.png 15_15-sky.png 15_15-sea.png 15_15-veranda.png
16_16-alps.png 16_16-gondola.png 16_16-quay.png 17_0-mountains.png
17_0-lake.png 17_0-pines.png 17_0-floatplane.png 17_0-branch.png
18_18-sunset.png 18_18-ridge.png 18_18-pavilion.png 19_19-sky.png
19_19-thread.png 19_19-magpies.png 20_20-village.png 20_20-trees.png
20_20-room.png 21_21-sky.png 21_21-fireworks.png 21_21-roofs.png
22_1-hills.png 22_1-hedge.png 22_1-meadow.png 22_1-rabbit.png
22_1-flowers-eggs.png 23_23-sky.png 23_23-bridge.png 23_23-temple.png
24_24-sky.png 24_moon.png 24_sea.png 24_24-osmanthus.png
25_25-sky.png 25_25-village.png 25_25-altar.png 26_26-sky.png
26_26-hills.png 26_26-pumpkin.png 27_27-sky.png 27_27-village.png
27_27-lantern.png
""".split():
    BY_PATH[ROOT + "QuietMotion/" + asset] = BY_PATH[ROOT + "QuietLandscape.swift"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="+", help="仓库相对路径，每个文件一个参数")
    cases = {}
    partial = {}
    unmapped = []
    for path in dict.fromkeys(parser.parse_args().paths):
        if path not in BY_PATH:
            unmapped.append(path)
            continue
        scope, missing, methods = BY_PATH[path]
        partial[path] = {"covered": scope, "not_covered": missing}
        for method in methods:
            cases.setdefault(method, []).append(path)
    print(json.dumps({
        "cases": cases,
        "only_testing": [PREFIX + method for method in cases],
        "partial": partial,
        "unmapped": unmapped,
    }, ensure_ascii=False, indent=2))
    return 1 if partial or unmapped else 0


if __name__ == "__main__":
    raise SystemExit(main())
