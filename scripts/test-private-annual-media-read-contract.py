#!/usr/bin/env python3
"""Static actual-source wiring and explicitly synthetic stage ordering model; no Swift or real data."""
from pathlib import Path
from itertools import product
app=Path(__file__).resolve().parents[1]/"ios/App/App"
read=lambda name:(app/(name+".swift")).read_text("utf8")
manager=read("BearyAppLockScene").split("final class BearyAppLockManager",1)[1]
for start,end in [("func connect(","let cold"),("func disconnect(","scene.disconnect"),("func resign(","scene.resign"),("func noteEnteredBackground(","scene.background"),("private func installLockIfNeeded(","scene.cover")]:
    body=manager.split(start,1)[1].split(end,1)[0]
    assert "revokePrivateReadState()" in body,start
assert "scene.activate()" in manager and "publishPrivateReadState()" in manager
assert "scene.window === window" in manager and "effects.owner == owner" in manager
assert manager.index("if privateReads.revoke()") < manager.index("Self.privateReadsRetired")
assert "if privateReads.publish(connection: connection, owner: owner)" in manager
source=read("BearyProfilePhotosViewControllerPermissions")
assert "source: ticketOnly" in source and "proof?.permitsAnnualPhoto(photo)" in source
assert "permit.isCurrent && source.isCurrent && permit.isCurrent" in source
assert "source.withCurrentRead" in source and "withLocalMutation(clear)" in source
proof=read("BearyProfilePhotoItem")
assert "permitted[id.entryId]" in proof and "keys[id.imageIndex] == id.imageKey" in proof
assert "row.isContentExposable, !row.isFaceLocked" in proof
loader=read("BearyNativeImageLoading")
restricted=loader.split("func privateLocalImage(",1)[1].split("\n    }",1)[0]
assert "read.withRead" in restricted and "read.mayStartStage" in restricted
for forbidden in ("BearyOwnMediaStore", "diskData(", "cachedMemory", "storeMemory", "URLSession", "imageURL(", "contentHashKey(", "matchesContentHash(", "thumb:"):
    assert forbidden not in restricted,forbidden
assert "isCanonicalPrivateMediaHash(hash)" in restricted and "privateVerifiedLocalMediaData(rawHash: hash, admit: admit)" in restricted
assert "BearyCrypto.sha256Hex(bytes) == hash, admit()" in restricted
assert "isCanonicalPrivateMediaHash(photo.imageKey)" in source
# The original annual ticket already checks confirmed local identity, owner/session
# epoch, clear and row publication. Loader nil alone never grants authority.
assert "owner == BearyBookmarkStore.currentOwner()" in source
assert "SessionManager.shared.isConfirmedLocalGuest" in source
assert "BearyProfilePhotoProof.admitsPDFImage(" in restricted
assert "loaderAccount: currentAccountId, ticketCurrent: read.mayStartStage" in restricted
assert "currentAccountId == account" not in restricted
admission=proof.split("static func admitsPDFImage(",1)[1].split("\n    }",1)[0]
assert "guard ticketCurrent else { return false }" in admission
assert "account == BearyGuestLANIdentity.accountId" in admission
assert "loaderAccount == nil || loaderAccount == account" in admission
assert "account > 0 && loaderAccount == account" in admission
scene=read("SceneDelegate")
assert "if let cachedUser = SessionManager.shared.restoreCachedUserFromVault()" in scene
assert "BearyImageLoader.shared.setAccount(cachedUser.id)" in scene
assert "BearyImageLoader.shared.setAccount(user?.id ?? SessionManager.localAccountId)" in scene
# Synthetic cold-start and cross-identity matrix; native helper is also in XCTest.
def admits(account, loader, original_ticket):
    return original_ticket and ((account == -1 and loader in (None,-1)) or (account > 0 and loader == account))
assert admits(-1,None,True) and admits(-1,-1,True)
assert not admits(-1,None,False) and not admits(-1,-1,False)
assert not admits(-1,42,True) and not admits(42,None,True) and not admits(42,-1,True)
assert admits(42,42,True) and not admits(42,42,False) and not admits(42,43,True)
assert not admits(0,0,True) and not admits(-2,-2,True)
cloudSource=read("BearyCloudKitSync")
readonly=cloudSource.split("func readOnlyMediaCandidates(",1)[1].split("\n    }",1)[0]
for forbidden in ("ensureDirectory", "persistentFileURL", "registryCache", "FileManager"):
    assert forbidden not in readonly,forbidden
raw=cloudSource.split("func privateVerifiedLocalMediaData(",1)[1].split("\n    }",1)[0]
assert "localMediaCandidates(forKey: rawHash, createDirectories: false)" in raw
assert "isCanonicalPrivateMediaHash(rawHash)" in raw and "currentMediaPurgeGeneration()" in raw
verify=cloudSource.split("func readCanonicalPrivateMedia(",1)[1].split("\n    }",1)[0]
assert verify.index("isCanonicalPrivateMediaHash(rawHash)")<verify.index("let paths = candidates()")<verify.index("firstVerifiedMediaData")
canon=cloudSource.split("func isCanonicalPrivateMediaHash(",1)[1].split("\n    }",1)[0]
assert "key.utf8.count == 64" in canon and "48...57" in canon and "97...102" in canon
cloud=cloudSource.split("func firstVerifiedMediaData(",1)[1].split("func verifiedLocalMediaData(",1)[0]
assert cloud.index("guard admit()")<cloud.index("Data(contentsOf: candidate)")<cloud.index("admit(),")<cloud.index("sha256Hex")
annual=read("BearyAnnualActions"); section=read("BearyAnnualReader"); report=read("BearyAnnualReportViewController"); presentation=read("BearyReviewPresentation")
work=annual.split("private func load(_ photo:",1)[1].split("\n    }",1)[0]
assert work.index("capturePhoto?(photo,window)")<work.index("queue.addOperation(operation)")
assert "section.isCurrent, read.mayStartStage" in work and "self.window === window" in work
assert "privateLocalImage(read, downsampleToWidth: 900)" in work and "cachedImageIncludingDisk" not in annual
assert "privateLocalImage(read, downsampleToWidth: 900) { !operation.isCancelled }" in work
assert "admitStage() && read.mayStartStage" in restricted and "&& admitStage()" in restricted
assert "self.canLoadPhotos" in work and "defer { delivered.signal() }" in work
assert work.index("DispatchQueue.main.async")<work.index("delivered.wait()")
assert "waitUntilAllOperationsAreFinished" not in section+annual+report
pause=section.split("func pausePhotosForShare(",1)[1].split("func endPhotoShare(",1)[0]
for token in ("sharePause = token","paused = true","discardMedia()","paper.layer.contents = nil","rows = []","scrubTable()","accessibilityElementsHidden = true"):
    assert token in pause,token
assert "sectionPermit" not in pause
assert "sharePause == nil" in section and "photoHostVisible?() == true" in section
assert "guard sharePause == nil else { return }" in section
assert report.index("reader.pausePhotosForShare(token)")<report.index("BearyShareSheet.present(activity, from: self, sourceView: sender")
assert "self.presentedViewController == nil && self.annualShareToken == nil" in report
assert "annualShareToken == token, presentedViewController == nil" in report
assert "annualShareSheet?.presentingViewController == nil" in report
assert "reviewSource === annualShareSource" in report and "viewIfLoaded?.window === annualShareWindow" in report
assert "openingReader?.endPhotoShare(token)" in report and "sectionPermit = nil" in section.split("func endPhotoShare(",1)[1].split("#if DEBUG",1)[0]
assert "awaitShareDismissal(token" in report and "remaining: remaining - 1" in report
# Independent synthetic exact-token host / delivery model, not native UIKit.
for event in ("cancel","owner","lock","other sheet","stale completion"):
    token = object()
    current = token
    generation = 0
    waiting = [(generation,object()),(generation,object())]
    generation += 1 # retire before presenting
    presented = True
    old_grant = event not in ("owner","lock")
    delivered = [item for captured,item in waiting if captured == generation and not presented]
    assert not delivered
    finished = object() if event == "stale completion" else token
    presented = event == "other sheet"
    reopen = finished is current and not presented and old_grant
    assert reopen == (event == "cancel")

assert "images.count >= 11" in work and "queue.maxConcurrentOperationCount=2" in section
assert "sectionPermit?.isCurrent == true" in section and "sectionPermit = captureSection?(window)" in section
assert "privateReadsRetired" in section and "privateReadsActivated" in section
suspend=section.split("private func suspend()",1)[1].split("\n    }",1)[0]
assert "sectionPermit=nil" in suspend and "discardMedia()" in suspend and "scrubTable()" in suspend
assert "self.reviewSource === openingSource" in report and "self.viewIfLoaded?.window === window" in report
assert "originalSection?.isCurrent == true" in report and "requiresSection" in report
assert "ticket.capturePrivateMediaRead" in presentation and "imageIndex: photo.occurrence" in presentation
# Independent synthetic generation model: returning to the same booleans/ID
# is not the original receipt. Queue-stage admission uses captured generations.
stages=("canonical resolve", "first immutable candidate", "next immutable candidate", "verify", "decode", "private publish")
causes={"app lock":0,"lock ABA":0,"auth ABA":1,"clear":2,"row lock/archive":3,"trash/purge":3,"reconnection":0}
class Model:
    def __init__(self):
        self.epochs=[0,0,0,0]; self.captured=tuple(self.epochs); self.operations=[]
    def revoke(self,cause):
        self.epochs[causes[cause]]+=2 if "ABA" in cause else 1
    def perform(self,stage):
        if tuple(self.epochs)!=self.captured: return False
        self.operations.append(stage);return True
for cause,before in product(causes,range(len(stages)+1)):
    m=Model()
    for i,stage in enumerate(stages):
        if i==before: m.revoke(cause)
        m.perform(stage)
    assert m.operations==list(stages[:before]),(cause,before)
print("PASS actual source guards;",len(causes)*(len(stages)+1),"synthetic ordering cases; no native claim")
