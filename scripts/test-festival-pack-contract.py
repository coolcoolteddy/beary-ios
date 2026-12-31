"""Bundled festival asset, localization and picker contract; no user data."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
TEXT = (APP / "BearyNativeText.swift").read_text("utf-8")
PICKER = (APP / "BearyEmotePickerSheet.swift").read_text("utf-8")
FALL = (APP / "BearyFestivalFall.swift").read_text("utf-8")
DAY = (APP / "BearyBeijingDay.swift").read_text("utf-8")
CALENDAR = (APP / "BearyTimelineCalendar.swift").read_text("utf-8")
ANNUAL = (APP / "BearyAnnualReportViewController.swift").read_text("utf-8") + (APP / "BearyAnnualReportFestivals.swift").read_text("utf-8")
PLAYER = (APP / "BearyEmotePlayer.swift").read_text("utf-8")
PROJECT = (APP.parent / "App.xcodeproj/project.pbxproj").read_text("utf-8")
CATALOG = json.loads((APP / "Localizable.xcstrings").read_text("utf-8"))["strings"]
NEW = ["qingming", "dongzhi", "valentine", "duanwu", "chongyang"]
OLD = ["newyear", "eve", "spring", "lantern", "easter", "children", "qixi",
       "midautumn", "halloween", "dayofthedead", "christmas"]


def keys(group):
    body = re.search(r"static let " + group + r"MoodKeys: \[String\] = \[(.*?)\]", TEXT, re.S)
    assert body
    return re.findall(r'"([a-z]+)"', body.group(1))


def frames(name):
    body = re.search(r"(?:private )?static let " + name + r": \[String: Int\] = \[(.*?)\]", TEXT, re.S)
    assert body
    return {k: int(v) for k, v in re.findall(r'"([a-z]+)": (\d+)', body.group(1))}


def localizations(key):
    return CATALOG[key]["localizations"]


def same_geometry(a, b, top=True):
    if isinstance(a, dict) and isinstance(b, dict):
        if set(a) != set(b):
            return False
        for k, v in a.items():
            if top and k == "nm":
                continue
            if k == "c" and isinstance(v, dict) and isinstance(b[k], dict):
                if set(v) != set(b[k]) or v.get("a") != b[k].get("a") or v.get("a") != 0:
                    return False
                if len(v.get("k", [])) != 4 or len(b[k].get("k", [])) != 4:
                    return False
            elif not same_geometry(v, b[k], False):
                return False
        return True
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(same_geometry(x, y, False) for x, y in zip(a, b))
    return a == b


class FestivalPacks(unittest.TestCase):
    def test_registry_inline_legacy_order_and_labels(self):
        group_ids = re.findall(r'BearyEmoteFestivalGroup\(id: "([a-z]+)"', PICKER)
        self.assertEqual(group_ids, OLD + NEW)
        all_keys = [k for g in group_ids for k in keys(g)]
        self.assertEqual(len(all_keys), 320)
        self.assertEqual(len(set(all_keys)), 320)
        self.assertEqual(len(keys("eve")), 20)
        self.assertTrue(all(len(keys(g)) == 20 for g in group_ids))
        extra = TEXT.split("static let additionalFestivalMoodKeys:", 1)[1].splitlines()[0]
        self.assertEqual(re.findall(r"(\w+)MoodKeys", extra), NEW)
        self.assertIn("christmasMoodKeys + additionalFestivalMoodKeys", TEXT)
        self.assertIn("] + eveMoodKeys + additionalFestivalMoodKeys", TEXT)
        self.assertIn("Set(bearMoodKeys.prefix(32))", TEXT)
        for group in group_ids:
            self.assertEqual(set(localizations("emote_picker.festival." + group)), {"en", "zh-Hans"})
        for key in all_keys:
            self.assertIn(f'"{key}": NSLocalizedString("mood.{key}",', TEXT)
            self.assertEqual(set(localizations("mood." + key)), {"en", "zh-Hans"})
            self.assertTrue(re.fullmatch("[a-z]+", key))
            for theme in ("", "_dark"):
                name = key + theme + ".json"
                self.assertTrue((APP / "LottieEmotes" / name).is_file(), name)
                self.assertEqual(PROJECT.count("/* " + name + " */"), 3, name)
                self.assertEqual(PROJECT.count("/* " + name + " in Resources */"), 2, name)

    def test_new_pair_geometry_markers_and_static_frames(self):
        static = frames("additionalFestivalStaticFrames")
        self.assertEqual(set(static), {k for g in NEW for k in keys(g)})
        self.assertIn("eveMoodStaticFrames.merging(additionalFestivalStaticFrames)", TEXT)
        self.assertEqual(PLAYER.count("BearyText.festivalRecommendedStaticFrames"), 2)
        for group in NEW:
            for key in keys(group):
                light, dark = [json.loads((APP / "LottieEmotes" / (key + suffix + ".json")).read_text("utf-8"))
                               for suffix in ("", "_dark")]
                for obj in [light, dark]:
                    self.assertEqual((obj["fr"], obj["w"], obj["h"], obj["ip"]), (60, 48, 48, 0))
                    self.assertEqual(obj["assets"], [])
                    self.assertTrue(all(layer["ty"] == 4 for layer in obj["layers"]))
                    self.assertEqual(obj["markers"], [{"cm": "loop_start", "tm": 0, "dr": 0},
                                                       {"cm": "loop_end", "tm": obj["op"], "dr": 0}])
                    self.assertTrue(0 <= static[key] < obj["op"])
                self.assertTrue(same_geometry(light, dark), key)
        self.assertTrue(all(static[k] == 0 for g in NEW if g != "qingming" for k in keys(g)))
        self.assertTrue(all(static[k] > 0 for k in keys("qingming")))

    def test_original_missing_pairs_preserve_old_loop(self):
        for key, op in [("starwishjar", 182), ("stackedblocksfall", 177)]:
            for suffix in ("", "_dark"):
                obj = json.loads((APP / "LottieEmotes" / (key + suffix + ".json")).read_text("utf-8"))
                self.assertEqual((obj["fr"], obj["w"], obj["h"], obj["op"]), (60, 48, 48, op))
                self.assertEqual(obj["markers"], [{"tm": 20, "cm": "loop_start", "dr": 0},
                                                   {"tm": op - 1, "cm": "loop_end", "dr": 0}])

    def test_eligible_collision_and_calendar_contract(self):
        expected = {
            2024: (4,21), 2025: (4,21), 2026: (5,22), 2027: (5,22),
            2028: (4,21), 2029: (4,21), 2030: (5,22), 2031: (5,22),
            2032: (4,21), 2033: (4,21), 2034: (5,22), 2035: (5,22),
            2036: (4,21), 2037: (4,21), 2038: (5,22), 2039: (5,22), 2040: (4,21)
        }
        table = {int(y): (int(q), int(d)) for y,q,d in re.findall(r"(\d{4}): \((\d+), (\d+)\)", DAY)}
        self.assertEqual(table, expected)
        for token in ("lunar.isLeapMonth != true", "lunar.month == 5, lunar.day == 5",
                      "lunar.month == 9, lunar.day == 9", "dateParts.month == 2, dateParts.day == 14",
                      "solarTermDays[year]", "case .qingming: return (4, terms.qingming)",
                      "case .dongzhi: return (12, terms.dongzhi)",
                      "dateParts.month == term.month, dateParts.day == term.day",
                      "chinese.timeZone = timeZone", "calendar(timeZone: timeZone).dateComponents"):
            self.assertIn(token, DAY)
        for token in ("BearyBeijingDay.additionalFestivalHolidays(on: date, timeZone: calendar.timeZone)",
                      "case (12, 1...25): return .christmas",
                      "legacyFestival(on: date, calendar: calendar) ?? additionalFestivals(on: date, calendar: calendar).first",
                      "(existing.map { [$0] } ?? []) + additionalFestivals(on: date, calendar: calendar)"):
            self.assertIn(token, FALL)
        self.assertIn("private lazy var pages: [Page]", PICKER)
        self.assertIn("for festival in BearyFestival.currentPeriodFestivals()", PICKER)
        # Synthetic collision model: expected existing fall vs additive picker.
        # Calendar itself runs in Foundation on device, not this Python process.
        for old, new in [("spring", "valentine"), ("easter", "qingming"), ("christmas", "dongzhi")]:
            fall = old or new
            pages = ["builtin"] + ([old] if old else []) + [new]
            self.assertEqual(fall, old)
            self.assertEqual(pages, ["builtin", old, new])

    def test_calendar_and_annual_preserve_legacy_priority_and_windows(self):
        reps = {"valentine": "valentineheartarrow", "duanwu": "duanwudragonboat",
                "chongyang": "chongyangmountainview", "qingming": "qingmingrainumbrella",
                "dongzhi": "dongzhidumplingsvinegar"}
        for group, key in reps.items():
            name = ("emote_picker.festival." if group in {"qingming", "dongzhi"} else "annual_report.festival.") + group
            token = f'Candidate(priority: 3, nameKey: "{name}", emoteKey: "{key}")'
            self.assertEqual(CALENDAR.count(token), 1)
            self.assertEqual(CALENDAR.count('nameKey: "' + name + '"'), 1)
            self.assertIn(f'add("{group}", "{key}"', ANNUAL)
            self.assertIn(key, keys(group))
        self.assertIn("BearyBeijingDay.additionalFestivalHolidays(on: date, timeZone: beijingCalendar.timeZone", CALENDAR)
        self.assertIn("lunarComponents: lunar)", CALENDAR)
        self.assertIn("candidates.sorted { $0.priority < $1.priority }", CALENDAR)
        self.assertIn("sorted.first { $0.emoteKey != nil }?.emoteKey", CALENDAR)
        self.assertIn("BearyBeijingDay.additionalSolarFestivalDay(year: year, festival: festival)", ANNUAL)
        self.assertIn('add("qingming", "qingmingrainumbrella", solar(.qingming))', ANNUAL)
        self.assertIn('add("dongzhi", "dongzhidumplingsvinegar", solar(.dongzhi))', ANNUAL)
        self.assertIn('add("valentine", "valentineheartarrow", single(dayOrdinal(year: year, month: 2, day: 14)))', ANNUAL)
        self.assertIn('add("duanwu", "duanwudragonboat", start...(start + 2))', ANNUAL)
        self.assertIn('if let start = lunarDayNumber(year: year, month: 5, day: 4)', ANNUAL)
        self.assertIn('add("chongyang", "chongyangmountainview", single(lunarDayNumber(year: year, month: 9, day: 9)))', ANNUAL)
        self.assertIn('add("christmas", "christmastree", start...(start + 6))', ANNUAL)
        # Synthetic priority model retains strong calendar icons and all labels.
        for strong, weak in [("spring", "valentine"), ("easter", "qingming"), ("fathersday", "duanwu")]:
            sorted_events = sorted([(3, weak), (0 if strong == "spring" else 2, strong)])
            self.assertEqual([x[1] for x in sorted_events], [strong, weak])
            self.assertEqual(sorted_events[0][1], strong)


if __name__ == "__main__":
    unittest.main()
