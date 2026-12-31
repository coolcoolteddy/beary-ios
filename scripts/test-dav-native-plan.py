"""Offline regressions for Xcode plan selection. Does not launch Xcode or a device."""
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, main
from unittest.mock import patch
import importlib.util
import plistlib

spec = importlib.util.spec_from_file_location("acceptance", Path(__file__).with_name("run-dav-native-acceptance.py"))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class DAVRunnerTests(TestCase):
    def test_builds_plan_explicitly_without_assuming_filename_or_reusing_cache(self):
        with TemporaryDirectory() as folder, patch.object(runner, "ROOT", Path(folder)):
            stale = Path(folder) / "build/Build/Products/BearyCoreTests_old.xctestrun"
            stale.parent.mkdir(parents=True)
            stale.write_bytes(plistlib.dumps({runner.TARGET: {}}))

            def build(seconds, *args):
                self.assertEqual(args[0], "xcodebuild")
                self.assertIn("build-for-testing", args)
                self.assertEqual(args[args.index("-scheme") + 1], runner.TARGET)
                products = Path(args[args.index("-derivedDataPath") + 1]) / "Build/Products"
                self.assertNotEqual(products, stale.parent)
                products.mkdir(parents=True)
                target = {"BlueprintName": runner.TARGET, "EnvironmentVariables": {"other": "kept"}}
                plan = {"TestConfigurations": [{"TestTargets": [target]}]}
                (products / "TestPlan-simulator.xctestrun").write_bytes(plistlib.dumps(plan))
                (products / "Other.xctestrun").write_bytes(plistlib.dumps({"OtherTests": {}}))

            with patch.object(runner, "command", side_effect=build) as calls:
                path = runner.build_plan("kk7hlt07q9-1-aaaabbbb")
                calls.assert_called_once()
                self.assertEqual(path.name, "TestPlan-simulator.xctestrun")
                before = path.read_bytes()
                copy = runner.isolated_run(path, "fresh-id")
                self.assertEqual(path.read_bytes(), before)
                env = runner.core_targets(plistlib.loads(copy.read_bytes()))[0]["EnvironmentVariables"]
                self.assertEqual(env, {"other": "kept", "BEARY_DISPOSABLE_TEST_HOST": "1",
                                       "BEARY_DAV_DISPOSABLE_SIMULATOR": "fresh-id"})
                with self.assertRaises(FileExistsError):
                    runner.build_plan("kk7hlt07q9-1-aaaabbbb")

    def test_no_plan_or_ambiguous_plan_fails_before_any_device(self):
        with TemporaryDirectory() as folder:
            products = Path(folder)
            with self.assertRaises(RuntimeError):
                runner.find_run(products)
            for name in ["a", "b"]:
                (products / (name + ".xctestrun")).write_bytes(plistlib.dumps({runner.TARGET: {}}))
            with self.assertRaises(RuntimeError):
                runner.find_run(products)


if __name__ == "__main__":
    main()
