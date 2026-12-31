#!/usr/bin/env python3
"""Exact approved lunar new year's eve v5.2 resources and wiring."""
import hashlib
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
PROJECT = ROOT / "ios/App/App.xcodeproj/project.pbxproj"
ASSETS = [
    ('evecouplet', 'evecouplet.json', '84e974ff9cf10453b8a8ccde11638059eaba60c44d72bf96ddf1bdc8e64c6e86', 174, 87),
    ('evecouplet', 'evecouplet_dark.json', '983a6ddf0be48c533b68f0c5e49cf39b3b39bb4e86a9557b9923f553e6805b48', 174, 87),
    ('evepapercut', 'evepapercut.json', 'f1f89c42a7319e3864670ce434cff758a744ee5ce241ce8412ef9ad31cadd25f', 153, 116),
    ('evepapercut', 'evepapercut_dark.json', '08957ad029dcaee238b9944611dc8272863a6b3f1dd2c2b03813e25f36e9dab2', 153, 116),
    ('evehomecoming', 'evehomecoming.json', 'c1457889624da6b4e6aef0fe27d9bb8517b4ff39bbd06f59c2aeee6bf1026cdc', 306, 119),
    ('evehomecoming', 'evehomecoming_dark.json', 'b8f399c8905efb915e64ada391143183ae51a4409b85acdf851df747befbd7d1', 306, 119),
    ('everedlantern', 'everedlantern.json', '04e8e50c65647ea737c6c3f93422239563720b833d4e7739d2be8f80a8810f3a', 444, 89),
    ('everedlantern', 'everedlantern_dark.json', '813cc9e2dc7c74849b030e84302fe4c83f0e518482f4a2649c08dc1cc3b456c8', 444, 89),
    ('evehiddensteam', 'evehiddensteam.json', '56a33e27663d82c5034e1207fd862574371c1f069b489b8af5fb033f4da6ee2a', 153, 64),
    ('evehiddensteam', 'evehiddensteam_dark.json', 'b6add6bca28a3efbaaf5ba0faff494e6d7902a749670c5e1c8224407d6916b2a', 153, 64),
    ('evedumplingblessing', 'evedumplingblessing.json', '907bac9a91e7eb08b21869a856f2d3dd65a576c667941d9e457c632e957e9b83', 186, 35),
    ('evedumplingblessing', 'evedumplingblessing_dark.json', '945ac0c11348363e1ca21b52c0b79af59713a0155ea3c5ef0fa88339d5fd1a52', 186, 35),
    ('evegroceries', 'evegroceries.json', 'b27313d5f1a92b8931c5180866ff120ced05fe271b79cafe9b4467bf457bd6eb', 153, 63),
    ('evegroceries', 'evegroceries_dark.json', '39541c5123aa7db42274964e4f52a71cc3e611c8f19f3a14dad9c2da62b5ec8c', 153, 63),
    ('evespiritjar', 'evespiritjar.json', 'd4b29d19a98c38bb62b782397e53fbc8636ea957cc7d205740f1ddd26aed2a41', 210, 97),
    ('evespiritjar', 'evespiritjar_dark.json', '5779264e8eeaaee388d30a26e0425d2e7b78735a8acb0bd6056cf4252fe8c2b7', 210, 97),
    ('evereunionseat', 'evereunionseat.json', '3a317f20876a37b559c0dbbba2d315e05bae2fd862f589bd8cf55e2d3145b517', 252, 164),
    ('evereunionseat', 'evereunionseat_dark.json', 'e1f7f313c5b29b6e6ea0f8fb5468061468860e7955571459540a7d9728a62e30', 252, 164),
    ('evefish', 'evefish.json', 'f50b653bc12dbb5af876ff89fa5a9757f9b739ce3bd864663239a55f3a717992', 228, 96),
    ('evefish', 'evefish_dark.json', '3dcf5f91534ca51500d03a8809e6fa9ee1df2c75e2fcf5a05ee486ef17f9355b', 228, 96),
    ('evericecake', 'evericecake.json', '05fd8d5e12d8bf837e3d8a22cebce8f114c0431fcbd452b2586b647ecf0cda55', 141, 58),
    ('evericecake', 'evericecake_dark.json', '461076fbe1fe905fbfa23aa3b18f02a71c19b85d501d8556a41ffc2237b71b76', 141, 58),
    ('evejacket', 'evejacket.json', '6a9530281df02102d158c2953739f3f3378f85ab5ddbc0679e304d19b72f357e', 216, 127),
    ('evejacket', 'evejacket_dark.json', '9d4f735d5e8de44e1904c5a9c72835082b0c67adec799833dedfd03f68869666', 216, 127),
    ('evepillowsecret', 'evepillowsecret.json', '8dd29c80e52ef6f2614404081515cc56a9f6a06010e2bd0030bd4e1d6e1616c4', 348, 42),
    ('evepillowsecret', 'evepillowsecret_dark.json', '0194eac0237050c7edd4497540519ccac485b323f7aaccbf7af613ba30ce0d59', 348, 42),
    ('evetangerinepeel', 'evetangerinepeel.json', '58bf6319654f37f50789d4081be67876e9808f052c806b853595631ce875e2c7', 192, 108),
    ('evetangerinepeel', 'evetangerinepeel_dark.json', '35391b678bdf5d317638ea14655c09d06d90ac59a2638058f8227f1cec5229fc', 192, 108),
    ('evetearefill', 'evetearefill.json', '96afa627b40309d313c931d05031c7defc611aca70764a6fd38532205a0d68f6', 354, 173),
    ('evetearefill', 'evetearefill_dark.json', 'b2ecb6118a5741df0625d2077fdb043a431299f409a29e58bd96a7b56b6ce3df', 354, 173),
    ('everedcandle', 'everedcandle.json', '708825bda1f52c5642b06309fb2765beb9d9a5ddbc0e73adb565b57a4aacdac2', 480, 154),
    ('everedcandle', 'everedcandle_dark.json', '35683d3d672356cc2aa9b88296677e7b0e332144469bd7b5a99e970fe3d20034', 480, 154),
    ('evefirecrackers', 'evefirecrackers.json', '0e8dedcb8417e4dd5787733815782db7f580b506dc0080d6f61b31ec8e63c9ca', 129, 15),
    ('evefirecrackers', 'evefirecrackers_dark.json', 'a77988528b751cc9c0b14089c2343d8aab9a0dc78d8e73adb1c9da6ebfdbef4f', 129, 15),
    ('evebell', 'evebell.json', 'c5f86d98efba29607772324dc7855ac11d8c9d39c0ccf95a65e955a347bc6e44', 192, 71),
    ('evebell', 'evebell_dark.json', 'f3898440f4c826e112be43654772a87f2a5d1c37f0974e751a3d69402c6b086e', 192, 71),
    ('eveseeds', 'eveseeds.json', '8d4012f627fd9ce252c1056130e46088b0fd565c00ea4ac84eb5ced7f4c9b5d0', 126, 39),
    ('eveseeds', 'eveseeds_dark.json', '2530c89bb36f7ca0f6664458a66cd9b54c247c383585d4fca3e64f0dcaa03935', 126, 39),
    ('evelitwindow', 'evelitwindow.json', '05ffc15b3e7608b08d34d9b6bb19def06937459f2c840263c16d51e6b1187740', 540, 367),
    ('evelitwindow', 'evelitwindow_dark.json', '265e1998f71356e76af7c6e3f7e92c8dcce7066210893023de3624869e5ca9e2', 540, 367),
]

class EvePackTests(unittest.TestCase):
    def test_exact_payload_and_markers(self):
        self.assertEqual(len(ASSETS), 40)
        for key, filename, digest, op, static in ASSETS:
            with self.subTest(filename=filename):
                data = (APP / "LottieEmotes" / filename).read_bytes()
                self.assertEqual(hashlib.sha256(data).hexdigest(), digest)
                model = json.loads(data)
                self.assertEqual((model["w"], model["h"], model["fr"], model["ip"], model["op"]), (48, 48, 60, 0, op))
                self.assertEqual(model["markers"], [{"cm": "loop_start", "tm": 0, "dr": 0}, {"cm": "loop_end", "tm": op, "dr": 0}])
                self.assertFalse(model["assets"])
                self.assertTrue(0 <= static < op)
                if key in {"evepapercut", "evehomecoming", "evehiddensteam", "evedumplingblessing", "evepillowsecret"}:
                    self.assertTrue(any(layer.get("masksProperties") for layer in model["layers"]))

    def test_resources_and_static_frames(self):
        project = PROJECT.read_text()
        text = (APP / "BearyNativeText.swift").read_text()
        frames = text.split("static let eveMoodStaticFrames:", 1)[1].split("static let springMoodKeys:", 1)[0]
        for key, filename, _, _, still in ASSETS:
            self.assertEqual(project.count(f"path = LottieEmotes/{filename};"), 1)
            self.assertEqual(project.count(f"/* {filename} in Resources */"), 2)
            self.assertIn(f'"{key}": {still}', frames)
        keys = sorted(set(row[0] for row in ASSETS)); self.assertEqual(len(keys), 20)
        group = text.split("static let eveMoodKeys:", 1)[1].split("static let eveMoodStaticFrames:", 1)[0]
        self.assertEqual(sorted(re.findall(r'"([a-z]+)"', group)), keys)
        self.assertIn("newyearMoodKeys + eveMoodKeys + springMoodKeys", text)
        self.assertIn("] + eveMoodKeys", text)
        self.assertIn("Set(bearMoodKeys.prefix(32))", text)
        player = (APP / "BearyEmotePlayer.swift").read_text()
        self.assertIn("BearyText.festivalRecommendedStaticFrames[key]", player)
        self.assertIn("eveMoodStaticFrames.merging(additionalFestivalStaticFrames) { old, _ in old }", text)
        self.assertIn("return recommendedStaticFrame", player)
        self.assertIn("return min(loopEnd, endFrame - 1)", player)

    def test_localization_and_shared_date_surfaces(self):
        strings = json.loads((APP / "Localizable.xcstrings").read_text())["strings"]
        for name in ["emote_picker.festival.eve"] + ["mood." + key for key in {row[0] for row in ASSETS}]:
            for locale in ["zh-Hans", "en"]:
                self.assertTrue(strings[name]["localizations"][locale]["stringUnit"]["value"])
        picker = (APP / "BearyEmotePickerSheet.swift").read_text()
        self.assertIn('id: "eve", titleKey: "emote_picker.festival.eve", keys: BearyText.eveMoodKeys', picker)
        self.assertIn("for festival in BearyFestival.currentPeriodFestivals()", picker)
        day = (APP / "BearyBeijingDay.swift").read_text()
        self.assertIn("case 5: return .eve", day)
        self.assertIn("case 6: return .firstDay", day)
        self.assertIn("tomorrow.month == 1 && tomorrow.day == 1", day)
        self.assertIn("civil.date(byAdding: .day", day)
        fall = (APP / "BearyFestivalFall.swift").read_text()
        self.assertIn("lunarNewYearHoliday(on: date, timeZone: calendar.timeZone, lunarComponents: lunar)", fall)
        self.assertNotIn("case (1, 1): return .spring", fall)
        self.assertIn("legacyFestival(on: date, calendar: calendar) ?? additionalFestivals(on: date, calendar: calendar).first", fall)
        self.assertIn("(existing.map { [$0] } ?? []) + additionalFestivals(on: date, calendar: calendar)", fall)
        calendar = (APP / "BearyTimelineCalendar.swift").read_text()
        self.assertIn("lunarNewYearHoliday(on: date, timeZone: beijingCalendar.timeZone, lunarComponents: comps)", calendar)
        self.assertIn('nameKey: "emote_picker.festival.eve", emoteKey: "evecouplet"', calendar)
        annual = (APP / "BearyAnnualReportViewController.swift").read_text() + (APP / "BearyAnnualReportFestivals.swift").read_text("utf-8")
        self.assertIn('lunarNewYearDate(year: year, timeZone: festivalZone)', annual)
        self.assertIn('add("eve", "evecouplet", single(start - 1))', annual)
        self.assertIn('add("spring", "lantern", start...(start + 6))', annual)
        self.assertIn('case "newyear", "eve", "spring"', annual)

if __name__ == "__main__":
    unittest.main()
