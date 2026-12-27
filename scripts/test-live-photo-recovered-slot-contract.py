#!/usr/bin/env python3
"""Visible same-owner live-pair retry; no sync transport or actual media."""
from pathlib import Path
import subprocess
import os
import unittest
root = Path(__file__).resolve().parents[1]
ref = os.getenv("BEARY_SOURCE_REF")
def source(name):
    path = "ios/App/App/" + name + ".swift"
    return (subprocess.check_output(["git","show",ref + ":" + path], cwd=root).decode()
            if ref else (root / path).read_text(encoding="utf-8"))
def part(text,start,end):
    assert start in text and end in text, f"missing source boundary {start}"
    return text.split(start,1)[1].split(end,1)[0]
live = source("BearyLivePhoto")
cell = source("BearyTimelineCell")
timeline = source("BearyTimelineEntry")
class Contract(unittest.TestCase):
    def test_missing_movie_reaches_same_row_retry(self):
        self.assertIn("thumbLiveViews.contains { $0?.isWaitingForLocalPair == true }", cell)
        unchanged = part(timeline,"if unchanged {","let offset = tableView.contentOffset")
        self.assertIn("cell.retryRecoveredNormalLivePhotos(entry:",unchanged)
        self.assertIn("footerCorpusOwner(for: owner) == source",unchanged)
        self.assertIn("source == BearyBookmarkStore.currentOwner()",unchanged)
        self.assertNotIn("reloadData()",unchanged)
    def test_actual_pair_proof_and_visibility(self):
        retry = part(cell,"func retryRecoveredNormalLivePhotos(","func imageStripPosition(")
        for required in ("footerRenderedOwner == owner","currentOwner() == owner","displayAccountId == owner.accountId",
                         "archiveRevision(accountId: owner.accountId) == revision","!entry.isFaceLocked",
                         "!entry.isArchived","!entry.isSample","slot.convert(slot.bounds, to: window).intersects(window.bounds)",
                         "current.liveVideos?[still] == movie","current.images?.contains(still) == true",
                         "!current.isFaceLocked","!current.isArchived","!current.isSample","current.updatedAt == entry.updatedAt",
                         "self.thumbLiveViews[index] === overlay","ownerIsCurrent: ownerIsCurrent"):
            self.assertIn(required,retry)
    def test_waiting_only_local_verified_loader_and_callback(self):
        retry=part(live,"func retryRecoveredLocalPair(","func configure(staticKey:")
        for required in ("isWaitingForLocalPair","pendingStaticKey == staticKey","pendingLiveKey == liveKey",
                         "isContentHash(staticKey)","isContentHash(liveKey)","isLocalPhotoRetryCurrent(stillToken)",
                         "recoveredMediaInstallToken(key: liveKey)","evidence != lastReplayEvidence",
                         "lastReplayEvidence = evidence","localAdmission: localAdmission",
                         "currentAdmission: currentAdmission","token == self.loadToken",
                         "guard ownerIsCurrent(), case .ready(let photo) = outcome"):
            self.assertIn(required,retry)
        for forbidden in ("configure(","spinner.","play(","waitingForSync = true","clear()"):
            self.assertNotIn(forbidden,retry)
        self.assertLess(retry.index("guard ownerIsCurrent(), case .ready"),retry.index("self.liveView.livePhoto = photo"))
        self.assertNotIn("name: .bearySyncDidComplete",live)
        self.assertIn("guard let data = verifiedBytes(key) else { finish(.notSynced); return }",live)
        self.assertIn("guard current(request), request.localAdmission?() ?? true",live)
        self.assertIn("if request.replayID != nil { finish(.notSynced); return }",live)
        self.assertIn("request.replayID == nil",live)
        retryCell=part(cell,"func retryRecoveredNormalLivePhotos(","func imageStripPosition(")
        for required in ("RowSnapshot.capture()","captureLocalMutation()","matchesCommentSource(entry",
                         "acceptsLocalMutation(ticket)","proof.current()","proof.admitsCommentCallback"):
            self.assertIn(required,retryCell)
        cloud = source("BearyCloudKitSync")
        self.assertIn("let token = UUID()",cloud)
        self.assertIn('if assetField.hasPrefix("image") || assetField.hasPrefix("live")',cloud)
        self.assertIn("return stamp.token",cloud)
if __name__ == "__main__": unittest.main()
