"""Offline checks: no network, Apple tooling, real repository writes or CI."""
import argparse
import importlib.util
from pathlib import Path
import unittest
import tempfile
import uuid
from unittest.mock import patch

folder = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("accept", folder/"run-beary-batch-mac.py")
mac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mac)
good = dict(result="Passed", passedTests=1753, failedTests=0, skippedTests=7)
pin = argparse.Namespace(head="a"*40, tree="b"*40, base="c"*40)


class ReceiptTests(unittest.TestCase):
    def test_summary(self):
        self.assertEqual(mac.counts(good), dict(passed=1753, failed=0, skipped=7))
        for defect in [dict(result="Failed"),dict(failedTests=1),dict(passedTests=0),
                       dict(passedTests=True),dict(skippedTests=-1),dict(skippedTests=None)]:
            with self.assertRaises(RuntimeError):
                mac.counts({**good,**defect})
        with self.assertRaises(RuntimeError):
            mac.counts({})

    def test_pdf_no_skip(self):
        for n, skips in [(0,1),(1,1),(2,0)]:
            with self.assertRaises(RuntimeError):
                mac.counts(dict(good, passedTests=n, skippedTests=skips),one=True)
        self.assertEqual(mac.counts(dict(good, passedTests=1, skippedTests=0),one=True)["passed"],1)

    def test_wrong_version_or_worktree(self):
        values = [pin.head, pin.tree, pin.base, ""]
        with patch.object(mac,"output",side_effect=values):
            mac.pin(pin)
        for num in range(4):
            bad=values[:]
            bad[num]="d"*40
            with patch.object(mac,"output",side_effect=bad),self.assertRaises(RuntimeError):
                mac.pin(pin)
        with patch.object(mac,"output") as call,self.assertRaises(RuntimeError):
            mac.pin(argparse.Namespace(base="-x",head=pin.head,tree=pin.tree))
        call.assert_not_called()

    def test_simulators(self):
        with self.assertRaises(RuntimeError):
            mac.runtime_device({"watchOS":[]})
        day={"isAvailable":True,"name":"iPhone 16","deviceTypeIdentifier":"a.iPhone-16"}
        devices={"x.iOS-26":[dict(day,isAvailable=False),dict(day,name="iPad"),day]}
        self.assertEqual(mac.runtime_device(devices),("x.iOS-26","a.iPhone-16"))

    def test_real_inventory_and_reject_bad_subsets(self):
        ids = (folder/'beary-core-expected.txt').read_text().splitlines()
        rows = []
        for row in ids:
            status, name = row.split()
            rows.append("Test Case '-[BearyCoreTests."+name.replace('.', ' ', 1)+"]' "+status+" (0.1 seconds).")
        expected = mac.counts(good)
        self.assertEqual(len(mac.inventory("\n".join(rows),expected)),7)
        for bad in (rows[:-1],rows+rows[:1],[rows[0].replace("passed","skipped")]+rows[1:],
                    [rows[0].replace("passed","failed")]+rows[1:]):
            with self.assertRaises(RuntimeError):
                mac.inventory("\n".join(bad),expected)
        with self.assertRaises(RuntimeError):
            mac.inventory("\n".join(rows),dict(expected,passed=1))

    def test_dav_must_not_report_success(self):
        self.assertTrue(mac.needs_dav_review(["ios/App/App/BearyWebDAV.swift"]))
        self.assertTrue(mac.needs_dav_review(["scripts/run-dav-native-acceptance.py"]))
        for file in ("BearyEntrySyncStore","BearyDiaryAttachments","BearyDraftStoreCRUD","BearyBackupPackage"):
            self.assertTrue(mac.needs_dav_review(["ios/App/App/"+file+".swift"]))
        self.assertFalse(mac.needs_dav_review(["ios/App/App/BearyToday.swift"]))

    def test_dav_exact_head_is_required_before_any_native_work(self):
        with self.assertRaisesRegex(RuntimeError, "stop before native work"):
            mac.dav_authorized(pin, ["ios/App/App/BearyWebDAV.swift"])
        self.assertFalse(mac.dav_authorized(pin, ["ios/App/App/BearyToday.swift"]))
        approved = argparse.Namespace(**vars(pin), dav_head=pin.head)
        self.assertTrue(mac.dav_authorized(approved, ["ios/App/App/BearyToday.swift"]))
        self.assertTrue(mac.dav_authorized(approved, ["ios/App/App/BearyWebDAV.swift"]))
        with self.assertRaisesRegex(RuntimeError, "exact reviewed head"):
            mac.dav_authorized(argparse.Namespace(**vars(pin),dav_head=pin.base), [])
        with patch.object(mac.platform,'system',return_value='Darwin'), \
             patch.dict(mac.os.environ,{'BEARY_DISPOSABLE_MAC':'1'},clear=True), \
             patch.object(mac,'pin'), patch.object(mac.Path,'is_file',return_value=True), \
             patch.object(mac,'output',side_effect=['','ios/App/App/BearyWebDAV.swift']), \
             patch.object(mac.sp,'run') as native:
            with self.assertRaisesRegex(RuntimeError, "stop before native work"):
                mac.run(pin)
            native.assert_not_called()

    def test_dav_requires_four_exact_fresh_receipts(self):
        run_id = 'a'*32
        devices = [str(uuid.UUID(int=i+1)).upper() for i in range(4)]
        logs = [f"DAV isolated acceptance {i}: {name} on {devices[i-1]}"
                for i,name in enumerate(mac.DAV_TESTS,1)]
        final = "DAV isolated acceptance: 4 passed, 0 failed, 0 skipped"
        cases = ["Test Case '-[BearyCoreTests."+name.replace('/', ' ')+"]' passed (0.124 seconds)." for name in mac.DAV_TESTS]
        log = "\n".join(logs+cases+[final])
        success = dict(result='Passed', passedTests=1, failedTests=0, skippedTests=0)
        with tempfile.TemporaryDirectory() as temporary:
            paths = [Path(temporary)/f'DAVNative-{run_id}-1-abcdef12-{i}.xcresult'
                     for i in range(1,5)]
            for path in paths: path.mkdir()
            self.assertEqual([x['test'] for x in mac.dav_receipts(log, paths, run_id, lambda _:success)],
                             list(mac.DAV_TESTS))
            for bad in [paths[:-1],paths+[paths[0]], paths[1:]+[paths[1]]]:
                with self.assertRaises(RuntimeError):
                    mac.dav_receipts(log, bad, run_id, lambda _:success)
            other = Path(temporary)/f'DAVNative-{run_id}-1-12345678-4.xcresult'
            other.mkdir()
            with self.assertRaises(RuntimeError):
                mac.dav_receipts(log, paths[:3]+[other], run_id, lambda _:success)
            with self.assertRaises(RuntimeError):
                mac.dav_receipts(log, paths, 'b'*32, lambda _:success)
            for bad in ["\n".join(logs), "\n".join(logs+[final]), log.replace("]' passed", "]' skipped"), log+"\n"+cases[0],log.replace(mac.DAV_TESTS[0],mac.DAV_TESTS[1]),
                        log.replace(devices[1],devices[0]), log + "\n" + final]:
                with self.assertRaises(RuntimeError):
                    mac.dav_receipts(bad, paths, run_id, lambda _:success)
            for defect in [dict(skippedTests=1), dict(failedTests=1),
                           dict(passedTests=2), dict(result='Failed')]:
                with self.assertRaises(RuntimeError):
                    mac.dav_receipts(log, paths, run_id, lambda _:{**success,**defect})

    def test_pdf_paths(self):
        for path in ["ios/App/App/BearyPDFEngine.swift","ios/App/App/BearyPDFStudio.swift",
                     "ios/App/App/BearyPDFSource.swift","ios/App/App/BearyScreenshotSeed.swift",
                     "ios/App/BearyScreenshotTests/BearyScreenshotTests.swift",
                     "scripts/run-beary-batch-mac.py","scripts/beary-batch-pdf.sh",
                     "scripts/test-pdf-private-delivery-contract.py",
                     "scripts/run-bounded-ci-command.py",".depot/workflows/ios.yml"]:
            self.assertTrue(mac.PDF_PATH.fullmatch(path),path)
        self.assertIsNone(mac.PDF_PATH.fullmatch("docs/example.md"))

    def test_reject_personal_host(self):
        with patch.object(mac.platform,'system',return_value='Darwin'),patch.dict(mac.os.environ,{},clear=True):
            with self.assertRaisesRegex(RuntimeError,"isolated worker"):
                mac.run(pin)

    def test_no_automatic_workflow_in_fallback(self):
        template=(folder.parent/"docs/ci/depot-ios-manual.yml.example").read_text()
        self.assertIn("  workflow_dispatch:",template)
        for event in ("  push:", "  pull_request:", "  schedule:", "  pull_request_target:"):
            self.assertNotIn(event,template)
        self.assertIn("persist-credentials: false",template)
        self.assertIn('scripts/run-beary-batch-mac.py',template)


if __name__ == "__main__":
    unittest.main()
