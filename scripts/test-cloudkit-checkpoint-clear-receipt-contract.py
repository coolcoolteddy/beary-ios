#!/usr/bin/env python3
"""Local checkpoint removal receipt. Production source + isolated synthetic files."""
import tempfile
import unittest
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
ck = (app / "BearyCloudKitSync.swift").read_text()
settings = (app / "BearySettingsViewControllerDelete.swift").read_text()

class Source(unittest.TestCase):
    def test_epoch_two_independent_verified_receipts_and_failure_propagation(self):
        clear = ck.split("static func clear(directory override: URL? = nil,", 1)[1].split("static func purge(accountId:", 1)[0]
        self.assertLess(clear.index("clearEpoch += 1"), clear.index("removeCheckpointFileVerified"))
        self.assertIn("lock.withLock", clear)
        self.assertIn("else { return false }", clear)
        self.assertIn("let mirrorCleared = removeCheckpointFileVerified", clear)
        self.assertIn("let stateCleared = removeCheckpointFileVerified", clear)
        self.assertIn("return mirrorCleared && stateCleared", clear)
        self.assertIn("if !BearyCloudKitCheckpointStore.clear() {\n            failures += 1", settings)
        self.assertIn('"diaryFailed": failures != 0', settings)

    def test_only_regular_file_confirmed_absence_unknown_not_success(self):
        helper = ck.split("private static func removeCheckpointFileVerified(", 1)[1].split("static func clear(directory", 1)[0]
        self.assertIn("url.isFileURL", helper)
        self.assertIn("== .typeRegular else { return false }", helper)
        self.assertLess(helper.index("try attributes(url)"), helper.index("try remove(url)"))
        self.assertIn("guard checkpointFileMissing(error) else { return false }", helper)
        self.assertIn("_ = try attributes(url)\n", helper) # verify after remove
        self.assertGreaterEqual(helper.count("return checkpointFileMissing(error)"), 2)
        missing = ck.split("private static func checkpointFileMissing", 1)[1].split("private static func removeCheckpointFileVerified", 1)[0]
        self.assertIn("NSFileNoSuchFileError, NSFileReadNoSuchFileError", missing)
        self.assertIn("POSIXErrorCode.ENOENT", missing)

class Synthetic(unittest.TestCase):
    def test_two_receipts_partial_retry_unknown_false_success(self):
        with tempfile.TemporaryDirectory(prefix="beary-ck-clear-fixture-") as temp:
            root = Path(temp)
            mirror, state = root / "mirror", root / "state"
            mirror.write_bytes(b"synthetic")
            state.write_bytes(b"synthetic")
            def verified(file, remove, stat):
                try:
                    if not stat(file).is_file():
                        return False
                except FileNotFoundError:
                    return True
                except OSError:
                    return False
                try:
                    remove(file)
                except FileNotFoundError:
                    pass
                except OSError:
                    return False
                try:
                    stat(file)
                    return False
                except FileNotFoundError:
                    return True
                except OSError:
                    return False
            def stat(file):
                file.stat()
                return file
            def injected_remove(file):
                if file == mirror:
                    raise PermissionError()
                file.unlink()
            first = verified(mirror, injected_remove, stat)
            second = verified(state, injected_remove, stat)
            self.assertFalse(first and second)
            self.assertTrue(mirror.exists())
            self.assertFalse(state.exists())
            # A no-op "successful" remove does not pass the receipt.
            self.assertFalse(verified(mirror, lambda _: None, stat))
            # Unknown attributes do not count as an absent file.
            def denied(_):
                raise PermissionError()
            self.assertFalse(verified(mirror, lambda f: f.unlink(), denied))
            self.assertTrue(mirror.exists())
            self.assertTrue(verified(mirror, lambda f: f.unlink(), stat))
            self.assertTrue(verified(state, lambda f: f.unlink(), stat))
            mirror.mkdir()
            (mirror / "child").write_text("synthetic")
            self.assertFalse(verified(mirror, lambda f: f.unlink(), stat))
            self.assertTrue((mirror / "child").exists())

if __name__ == "__main__":
    unittest.main()
