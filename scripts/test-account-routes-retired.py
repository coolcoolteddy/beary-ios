"""Customer-visible account routes are retired; legacy identity guards stay."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
def source(name):
    return (root / (name + ".swift")).read_text(encoding="utf-8")
pages = source("BearyChromePages")
assert "BearyLoginSheet.make()" not in pages
assert "common.operation_unavailable" in pages.split("func presentLogin()")[1]
scene = source("SceneDelegate")
assert "GIDSignIn.sharedInstance.handle" not in scene
assert "BearyLoginBackupReminder.presentIfNeeded" in scene  # retain diary-protection reminder
nav = source("BearyNavigator")
assert 'url.host == "login"' not in nav and 'path == "/beary/login"' not in nav
assert 'common.login_action' not in source("BearyTimelineSections")
assert 'common.login_action' not in source("BearyTrashViewControllerBuild")
assert '#selector(retryTapped)' in source("BearyTrashViewControllerBuild")
assert 'christmas.claim_login' not in source("BearyChristmasActivity")
assert 'guard SessionManager.shared.currentUser != nil' in source("BearyChristmasActivity").split("private func claim()")[1]
assert "let isLocalEdit" in source("BearyChromeEntry")
assert "guard isLocalEdit else" in source("BearyChromeEntry")
assert "vc.onEditProfile" in source("BearyChromeLoginGate")
print("Account route removal contract passed")
