#!/usr/bin/env python3
"""Legal-text cache version-monotonicity contract (expert G, 22-3).

Source assertions plus a synthetic model of the guard in
BearyLegalServerText: display and cache-write both floor at
max(cached version, bundled BearyLegalTexts.version); a missing version
counts as below bundled; same-version responses may refresh the body;
the version line follows the displayed source; major-change notices
only fire above the floor. Not a UIKit/Swift runtime test.
"""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
app = root / "ios/App/App"
server = (app / "BearyLegalServerText.swift").read_text()
texts = (app / "BearyLegalTexts.swift").read_text()

# Bundled version constant exists and is now wired into the guard.
assert 'static let version = "' in texts
assert server.count("BearyLegalTexts.version") >= 3
assert "max(cachedVersion(for: doc, language: language) ?? \"\", BearyLegalTexts.version)" in server
assert "version >= BearyLegalTexts.version" in server

# Display: no unconditional cache-over-bundled fallback left.
assert "cachedText(for: doc) ?? bundledText(for: doc)" not in server
display = server.split("static func displayText", 1)[1].split("static func cachedUpdatedAt", 1)[0]
assert "cachedTextIsCurrent(for: doc)" in display
assert "return bundledText(for: doc)" in display

# Version line shares the display source decision and reuses the
# existing format key for both cache and bundled lines.
line = server.split("static func cachedUpdatedAt", 1)[1].split("static func pendingChangeNotice", 1)[0]
assert "cachedTextIsCurrent(for: doc)" in line
assert line.count('NSLocalizedString("settings.legal_version_format"') == 2
assert "let bundled = BearyLegalTexts.version" in line
assert "settings.legal_updated_date" not in server

# Refresh: guard (incl. missing-version rejection) runs before any
# cache write, and the floor is recomputed when the response lands.
refresh = server.split("static func refresh", 1)[1]
assert "let floorVersion = versionFloor(for: doc, language: requestLang)" in refresh
assert "let version = resp.version.nonBlank, version >= floorVersion" in refresh
assert refresh.index("version >= floorVersion") < refresh.index("defaults.set(text")
assert refresh.index("let floorVersion") < refresh.index("version >= floorVersion")
# Major-change notice baseline is the floor, not the raw old cache.
assert "if floorVersion != version, resp.major == true" in refresh
assert "noticeStore.record(doc: doc, language: requestLang, version: version, message: notice)" in refresh


# --- Synthetic model mirroring the guard ---
def display_source(cached_text, cached_version, bundled):
    if cached_text and cached_version and cached_version >= bundled:
        return "cache"
    return "bundled"


def floor(cached_version, bundled):
    return max(cached_version or "", bundled)


def accepts(resp_version, cached_version, bundled):
    return bool(resp_version) and resp_version >= floor(cached_version, bundled)


def notices(resp_version, cached_version, bundled, major):
    return accepts(resp_version, cached_version, bundled) and major \
        and floor(cached_version, bundled) != resp_version


B = "2026-12-22"
# Display: old / version-less / blank caches never cover bundled.
assert display_source("old", "2026-12-01", B) == "bundled"
assert display_source("old", None, B) == "bundled"
assert display_source("", "2027-01-01", B) == "bundled"
assert display_source(None, None, B) == "bundled"
assert display_source("same", B, B) == "cache"
assert display_source("new", "2027-01-01", B) == "cache"
# Version line source is the display source by construction (same
# cachedTextIsCurrent gate asserted above).

# Refresh acceptance: rollback / missing version rejected, same
# version may refresh the body, newer accepted.
assert not accepts("2026-12-01", None, B)          # below bundled
assert not accepts("2026-12-22", "2027-01-01", B)  # below cache
assert not accepts(None, None, B)                   # missing version
assert not accepts("", "2027-01-01", B)
assert accepts(B, "2026-12-01", B)                 # catches up to bundled
assert accepts(B, B, B)                             # same-version body refresh
assert accepts("2027-01-01", "2027-01-01", B)
assert accepts("2027-02-01", B, B)

# Major-change notice: only above the floor, never on rollback or
# same-version refresh; catching up to the bundled version is silent
# because bundled is already what the user sees.
assert notices("2027-02-01", B, B, True)
assert notices("2027-02-01", None, B, True)
assert not notices("2027-02-01", B, B, False)
assert not notices(B, "2026-12-01", B, True)
assert not notices(B, B, B, True)
assert not notices("2026-12-01", "2027-01-01", B, True)

print("expert G legal cache version-monotonicity contract passed")
