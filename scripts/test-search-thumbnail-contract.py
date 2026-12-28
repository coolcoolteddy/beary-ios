#!/usr/bin/env python3
"""B145. Run from any directory. Inspect the app entry, not a model of a photo loader."""
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
FILES = dict(rows="SearchViewControllerRows", render="SearchViewControllerRender",
             search="SearchViewControllerSearch", blur="NativeImagePrefetch",
             loader="NativeImageLoading", thumb="SearchThumbnail", states="SearchViewControllerStates")


def read_sources():
    sources = {name: (APP / f"Beary{stem}.swift").read_text(encoding="utf-8")
               for name, stem in FILES.items()}
    sources["proj"] = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    return sources


def compact(s):
    return re.sub(r"\s+", "", re.sub(r"/\*.*?\*/|//[^\n]*", "", s, flags=re.S))


def require(s, *items):
    for item in items:
        if compact(item) not in s:
            raise AssertionError(item)


def ordered(s, *items):
    pos = 0
    for item in items:
        part = compact(item)
        found = s.find(part, pos)
        if found < 0:
            raise AssertionError(item)
        pos = found + len(part)


def verify(sources):
    s = {key: compact(text) for key, text in sources.items()}
    ordered(s["search"], "renderResults(data: localOnly, query: trimmed, bindThumbnails: false)",
            "self.retainedSearchDisplayOwner = self.showingResults ? ticket.owner : nil",
            "self.retainedMineSearchSource = self.showingResults ? source : nil",
            "self.bindSearchThumbnails(mineResult.entries)")
    ordered(s["render"], "syncResultRowsReuse(", "if bindThumbnails { bindSearchThumbnails(mineEntries) }",
            "func appendResultRows(", "entryRowById[entryId] == nil", "inserted.append(entry)",
            "insertSectionRows(mineRows,", "bindSearchThumbnails(inserted)")
    ordered(s["states"], "func clearResultRows()", "view.removeFromSuperview()", "entryRowById = [:]")
    rows = s["rows"]
    require(rows, "thumb.contentMode = .scaleAspectFill",
            "thumbWrap.widthAnchor.constraint(equalToConstant: BearySearchThumbnail.points)",
            "thumbWrap.heightAnchor.constraint(equalToConstant: BearySearchThumbnail.points)",
            "row.registerForTraitChanges([UITraitDisplayScale.self])", "guard row.thumbnailBinding != nil else { return }",
            "row.traitCollection.displayScale",
            "self.bindSearchThumbnail(current, to: row, retry: true)",
            "if newSuperview == nil { retireThumbnail() }")
    ordered(rows, "binding.invalidate()", "thumbnailBinding = nil", "thumbnail?.bearySetImageWithBlurUp(url: nil)",
            "func bindSearchThumbnails(", "guard isMineSearchEntry(entry)", "bindSearchThumbnail(entry, to: row)",
            "guard entry.isContentVisible", "let key = entry.images?.first", "entryRowById[id] === row",
            "owner == currentSearchPresentationOwner()", "source.accountId == (owner.accountId ?? SessionManager.localAccountId)",
            "source.isCurrentForPresentation()", "BearySearchThumbnail(owner: owner, displayScale: scale)",
            "if !retry, row.thumbnailBinding?.matches(variant: variant, entryId: id, key: key) == true { return }",
            "row.retireThumbnail()", "BearySearchThumbnail.Binding(variant: variant, entryId: id, key: key)",
            "self.entryRowById[id] === row", "self.retainedSearchDisplayOwner == owner",
            "self.currentSearchPresentationOwner() == owner", "self.retainedMineSearchSource == source && source.isCurrentForPresentation()",
            "row.thumbnailBinding = binding", "if binding.isCurrent { thumb.image = sample }",
            "BearyImageURLs.imageURL(key: key, thumb: true)",
            "thumb.bearySetImageWithBlurUp(url: url, downsampleToWidth: CGFloat(variant.pixels),",
            "}, search: binding)")
    if "bearyFeedLoadImage(into:thumb" in rows or "bearyFeedPerformRetry(" in rows:
        raise AssertionError("unguarded full-size route")
    blur = s["blur"].partition("funcbearySetImageWithBlurUp(")[2]
    ordered(blur, "if search == nil, !forceRetry", "old.cancel()", "self.image = nil",
            "guard let url = url, search?.isCurrent != false",
            "cachedImage(url: url, downsampleToWidth: downsampleToWidth, searchThumbnail: search?.variant)",
            "guard bearyAcceptThumbnail(search) else { return }", "self.image = full",
            "cachedImage(url: url, downsampleToWidth: 32, searchThumbnail: search?.variant.preview)",
            "guard bearyAcceptThumbnail(search) else { return }", "self.image = tiny",
            "loadDetailed(url: url, downsampleToWidth: 32, searchThumbnail: search?.variant.preview)",
            "guard current == url, self.bearyImageLoadGeneration == loadGeneration else { return }",
            "guard self.bearyAcceptThumbnail(search) else { return }", "self.image = tiny",
            "func bearyAcceptThumbnail(", "guard search?.isCurrent != false else { bearySetImageWithBlurUp(url: nil) return false }",
            "func bearyLoadFullForBlurUp(", "guard bearyAcceptThumbnail(search) else { return }",
            "loadDetailed(url: url, downsampleToWidth: downsampleToWidth, searchThumbnail: search?.variant)",
            "guard current == url, self.bearyImageLoadGeneration == loadGeneration else { return }",
            "guard self.bearyAcceptThumbnail(search) else { return }", "self.image = img")
    if blur.count("ifletsearch{search.invalidate()self.bearySetImageWithBlurUp(url:nil)return}") != 2:
        raise AssertionError("cancelled search subscription must clear thumbnail and permit rebinding")
    full = re.findall(r"self\.bearyLoadFullForBlurUp\((.*?)\)", blur)
    if len(full) != 4 or not all("search:search," in call for call in full):
        raise AssertionError("missing search binding on final request")
    loader = s["loader"]
    key = "let key = searchThumbnail?.memoryKey(base: baseKey) ?? baseKey"
    ordered(loader, "networkDecodeSemaphore = DispatchSemaphore(value: 2)", "func cachedImage(", key,
            "cachedMemoryEntry(forKey: key", "func loadDetailed(", key, "cachedMemoryEntry(forKey: key",
            "if let existing = inFlight[key]", "Self.diskAndDecodeQueue.async", "func stillRequested() -> Bool",
            "return self.inFlight[key] === entry && !entry.subscribers.isEmpty",
            "guard stillRequested() else { return }", "Self.networkDecodeSemaphore.wait()",
            "defer { Self.networkDecodeSemaphore.signal() }",
            "guard stillRequested() else { return }", "if let searchThumbnail {",
            "img = autoreleasepool { searchThumbnail.decode(data: raw.data) }",
            "else { img = BearyImageLoader.decodedImage(data: raw.data, downsampleToWidth: downsampleToWidth) }",
            "} guard stillRequested() else { return }", "if searchThumbnail != nil {", "guard self.currentAccountId == bucket else {",
            "self.storeMemory(img, forKey: key,")
    require(s["thumb"], "static let points: CGFloat = 44", "ceil(Self.points * scale)", "copy.pixels = min(32, pixels)",
            r'"\(base)|search-fill:\(pixels):\(account):\(owner.sessionGeneration):\(owner.authEpoch)"',
            "let short = min(width, height)", "min(4096, ceil(Double(pixels) * Double(long) / Double(short)))",
            "kCGImageSourceShouldCache: false", "kCGImageSourceCreateThumbnailFromImageAlways: true",
            "kCGImageSourceCreateThumbnailWithTransform: true", "kCGImageSourceThumbnailMaxPixelSize: edge",
            "kCGImageSourceShouldCacheImmediately: true", "max(image.width, image.height) <= edge else { return nil }",
            "guard authorized?() == true else { invalidate() return false }", "func invalidate() { authorized = nil }",
            "self.variant == variant && self.entryId == entryId && self.key == key && isCurrent")
    ordered(s["thumb"], "BearyRAWImage.isDNG(data)", "BearyHDRGainMap.hasGainMap(data)",
            "image.preparingThumbnail(of: CGSize(width: side, height: side))",
            "max(cg.width, cg.height) <= edge else { return nil } return preview",
            "CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary)")
    if any(word in s["thumb"] for word in ("returnUIImage(data:", "write(to:", "storeMemory(", "jpegData(")):
        raise AssertionError("full fallback or source mutation")
    for name in ("BearySearchThumbnail", "BearyRAWImage", "BearyHDRGainMap", "BearySearchSnippet"):
        if sources["proj"].count(f"/* {name}.swift in Sources */,") != 2:
            raise AssertionError(name + " must be built by App and CoreTests")


if __name__ == "__main__":
    verify(read_sources())
    print("PASS search row, retained source, append, retry, blur, cache and bounded decode")
