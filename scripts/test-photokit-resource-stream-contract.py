#!/usr/bin/env python3
"""Source wiring for the shared verified resource sink; no photo or diary data."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]/"ios/App/App"
CROP=(ROOT/"BearyComposerCrop.swift").read_text()
HELPER=(ROOT/"BearyColors.swift").read_text().split("final class BearyResourceWriteSink",1)[1].split("extension FileManager",1)[0]

class ResourceStreamContract(unittest.TestCase):
    def test_both_resource_paths_use_one_throwing_writer(self):
        self.assertIn("readAssetResource(videoResource, maxBytes: BearyLivePhoto.maxVideoBytes)",CROP)
        self.assertIn("readAssetResource(resource, maxBytes: nil)", CROP)
        self.assertEqual(CROP.count("manager.requestData(for: resource"),1)
        self.assertNotIn("videoHandle.write(chunk)",CROP)
        self.assertNotIn("handle.write(chunk)",CROP)
        self.assertIn("try $0.write(contentsOf: $1)",HELPER)
        self.assertIn("try $0.close()",HELPER)
    def test_failure_and_overlimit_cancel_before_write(self):
        append=HELPER.split("func append(",1)[1].split("func finish(",1)[0]
        self.assertLess(append.index("next > $0"),append.index("try writeChunk(handle, chunk)"))
        self.assertIn("failure = .write",append)
        self.assertIn("cancelNow?()",append)
        self.assertIn("guard !finished, !cancellationDelivered",HELPER)
        self.assertIn("sink.setCancellation { manager.cancelDataRequest(requestID) }",CROP)
    def test_only_exact_nonempty_completed_bytes_return_data(self):
        for token in ("guard !finished else", "try closeHandle(handle)", "failed == nil, resourceSucceeded, expectedBytes > 0",
                      "FileManager.default.fileSize(at: url) == Int64(expectedBytes)",
                      "data.count == expectedBytes", "defer { try? FileManager.default.removeItem(at: url) }"):
            self.assertIn(token,HELPER)
        self.assertIn("sink.finish(resourceSucceeded: error == nil)",CROP)
        self.assertIn("videoDataByStrippingLocation",CROP)
        self.assertIn("composer.livephoto.oversize_not_added",CROP)
        self.assertIn("composer.livephoto.read_failed_not_added",CROP)
if __name__=="__main__":unittest.main()
