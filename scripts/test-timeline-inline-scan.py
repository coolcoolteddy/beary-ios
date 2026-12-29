#!/usr/bin/env python3
"""Execute the cell's own layout, window and overlay methods with synthetic labels.
Usage: python3 scripts/test-timeline-inline-scan.py [--ref REV]. Requires swiftc.
"""
import argparse, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
ref = argparse.ArgumentParser()
ref.add_argument("--ref")
revision = ref.parse_args().ref
def read(file):
    path = "ios/App/App/BearyTimeline" + file + ".swift"
    if revision:
        return subprocess.check_output(["git", "show", revision + ":" + path], cwd=root, text=True)
    return (root/path).read_text()
cell = read("Cell")
table = read("TableView")
def method(signature):
    i = cell.index(signature)
    return cell[i:cell.index("\n    }", i)+6]
assert "cell.configure(entry: configured," in table
assert "currentEntry = entry" in method("func configure(entry:")
assert "currentEntry = nil" in method("override func prepareForReuse()")
sealed = method("private func configureSealedCard(")
assert sealed.index("currentEntry = entry") < sealed.index("refreshGIFOverlays()")
# Only the Entry getters instrument reads. Leave token matching and production
# overlay control flow untouched, including the locked branch and attachment calls.
binding = cell[cell.index("    private var currentEntry: Entry?"):cell.index("    private(set) var footerRenderedOwner")]
overlay = cell[cell.index("    private var gifOverlaysHadTokens"):cell.index("    private func refreshGIFOverlays()")]
src = """
import Foundation
import XCTest
final class Reads { var bodies = 0; var titles = 0 }
struct Entry {
    let id = "same-id"
    var raw: String
    var heading = ""
    var reads = Reads()
    var title: String? { reads.titles += 1; return heading }
    var content: String? { reads.bodies += 1; return raw }
    var images: [String]? = ["synthetic"]
}
final class Overlay {
    var attached = 0, cleared = 0, visible = false
    func clear() { cleared += 1 }
    func setVisible(_ v: Bool) { visible = v }
    func attach(to label: Int, gifKeys: [String]) { attached += 1 }
    func attach(to label: Int, dark: Bool) { attached += 1 }
}
class Base { func layoutSubviews() {}; func didMoveToWindow() {} }
final class Cell: Base {
    var isLockFoamActive = false
    var window: Int? = 1
    // Optional adjacent artwork hook. No song host or live artwork is used.
    var songHost: Int?
    func receiveSongHost(_ host: Int) {}
    let bodyGIFOverlay = Overlay(), titleGIFOverlay = Overlay()
    let bodyMoodOverlay = Overlay(), titleMoodOverlay = Overlay()
    let contentLabel = 1, titleLabel = 2
    enum Style { case dark }
    struct Traits { let userInterfaceStyle = Style.dark }
    let traitCollection = Traits()
    struct Carousel { func syncLayout() {} }
    let imageCarousel = Carousel()
    func bind(_ e: Entry?) { currentEntry = e }
    func seal(_ e: Entry) { isLockFoamActive = true; currentEntry = e; refreshGIFOverlays() }
""" + binding + overlay + "\n".join(method(s) for s in [
    "override func layoutSubviews()", "override func didMoveToWindow()",
    "private func refreshGIFOverlays()"]) + """
}
final class TimelineScanTests: XCTestCase {
    func testLongPlainBinding() {
        let e = Entry(raw: String(repeating: "模拟 ab🧸 ", count: 4096))
        let c = Cell()
        c.bind(e)
        c.didMoveToWindow()
        for _ in 0..<64 { c.layoutSubviews() }
        print("65 refreshes, body reads:", e.reads.bodies, "title reads:", e.reads.titles)
        XCTAssertEqual(e.reads.bodies, 1)
        XCTAssertEqual(e.reads.titles, 1)
        XCTAssertEqual(c.bodyGIFOverlay.attached, 0)
    }
    func testRebindAndReattach() {
        let c = Cell()
        c.bind(Entry(raw:"plain")); c.layoutSubviews()
        let e = Entry(raw:"[gif:fake]")
        c.bind(e); c.layoutSubviews(); c.layoutSubviews()
        c.window = nil; c.didMoveToWindow()
        XCTAssertFalse(c.bodyGIFOverlay.visible)
        c.window = 2; c.didMoveToWindow()
        XCTAssertTrue(c.bodyGIFOverlay.visible)
        XCTAssertEqual(c.bodyGIFOverlay.attached, 3)
        c.bind(Entry(raw:"plain again")); c.layoutSubviews(); c.layoutSubviews()
        XCTAssertEqual(c.bodyGIFOverlay.cleared, 1)
        c.bind(nil); c.layoutSubviews()
        c.bind(Entry(raw:"",heading:"[mood:fake]")); c.layoutSubviews()
        XCTAssertEqual(c.titleMoodOverlay.attached, 4)
        c.bind(Entry(raw:"[mood:fake]")); c.layoutSubviews()
        c.bind(Entry(raw:"",heading:"[gif:fake]")); c.layoutSubviews()
        XCTAssertEqual(c.titleGIFOverlay.attached, 6)
    }
    func testSealAndReuse() {
        let c = Cell(), locked = Entry(raw:"[mood:hidden]")
        c.bind(Entry(raw:"[gif:fake]")); c.layoutSubviews()
        c.seal(locked); c.didMoveToWindow(); c.layoutSubviews()
        XCTAssertEqual(locked.reads.bodies+locked.reads.titles, 0)
        XCTAssertEqual(c.bodyGIFOverlay.cleared, 1)
        XCTAssertFalse(c.bodyMoodOverlay.visible)
        c.bind(nil); c.isLockFoamActive = false
        c.bind(Entry(raw:"plain")); c.layoutSubviews()
        XCTAssertEqual(c.bodyGIFOverlay.attached, 1)
    }
}
XCTMain([testCase([
 ("testLongPlainBinding",TimelineScanTests.testLongPlainBinding),
 ("testRebindAndReattach",TimelineScanTests.testRebindAndReattach),
 ("testSealAndReuse",TimelineScanTests.testSealAndReuse)])])
"""
with tempfile.TemporaryDirectory() as tmp:
    path = pathlib.Path(tmp)/"main.swift"
    path.write_text(src)
    subprocess.run(["swiftc", "-O", str(path), "-o", str(path.parent/"tests")], check=True)
    raise SystemExit(subprocess.run([str(path.parent/"tests")]).returncode)
