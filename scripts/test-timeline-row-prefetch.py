#!/usr/bin/env python3
"""Compile the production adjacent-row prefetch and visible width/key calculations.
Only synthetic entries. No UIKit, network, ImageIO, or real cache is exercised.
"""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[1] / 'ios/App/App'


def part(name, start, end):
    text = (app / ('Beary' + name + '.swift')).read_text()
    i = text.index(start)
    return text[i:text.index(end, i)]


swift = r'''
import Foundation
struct Entry {
    var images: [String]?
    var imgDims: [String:[Int]]? = nil
    var isFaceLocked = false
}
enum BearyImageLayout { case row, grid, carousel; static var current = Self.row }
enum BearyConnectivity { static var isOffline = false, isConstrained = false }
class UIScreen { static let main = UIScreen(); var scale: CGFloat = 3 }
enum BearyImageURLs {
    static func imageURL(key: String, thumb: Bool) -> URL? {
        key == "bundle" ? nil : URL(fileURLWithPath: "/synthetic/" + key + (thumb ? "_t" : ""))
    }
}
class BearyImageLoader {
    static let shared = BearyImageLoader()
    var calls: [(URL,CGFloat)] = []
    func load(url: URL, downsampleToWidth: CGFloat, completion: (Int) -> Void) -> Int {
        calls.append((url,downsampleToWidth))
        return 1
    }
    func shouldUseThumbnailOnly(forKey key: String) -> Bool {
        BearyConnectivity.isOffline || BearyConnectivity.isConstrained
    }
''' + part('NativeImageLoading','    private func memoryKey(for url:', '    /// S10') + r'''
    func key(_ item:(URL,CGFloat)) -> NSString {
        memoryKey(for:item.0,downsampleToWidth:item.1,bucket:7)
    }
}
''' + part('ImageStrip','func bearyStripWidth(forImageSize', '/// 图片条捏合') + part(
    'TimelinePrefetch','enum BearyTimelinePrefetchStrip', '/// 110：时间线首屏') + r'''
struct Section { let entries:[Entry] }
struct Path { let section: Int; let row: Int }
struct Table {
    let data: [Section]
    func currentSections() -> [Section] { data }
    func entryRow(forTableRow row:Int,section:Int) -> Int? { row }
    func willDisplay(_ indexPath:Path) {
''' + part('TimelineTableView','        // 110：相邻项图片预取', '        // N3：切日') + r'''
    }
}
struct Scroll { var bounds: CGRect }
func visible(_ entry: Entry,_ key:String,_ width:CGFloat) -> (URL,CGFloat) {
    let locked = entry.isFaceLocked
    let useCarousel = false, fitSingle = false
    let thumbsScrollView = Scroll(bounds:CGRect(x:0,y:0,width:width,height:216))
''' + part('TimelineCell','            let strip = locked ? BearyImageStrip.height', '            let widthConstraint = imageView.widthAnchor') + part(
    'TimelineCell','                let thumbOnly = BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: key)', '                    bearyFeedLoadImage(into: imageView') + r'''
        return (url,slotWidth * UIScreen.main.scale)
    }
    fatalError()
}
let loader = BearyImageLoader.shared
var failures = 0
func check(_ condition:Bool,_ name:String) {
    if !condition { print("FAIL",name); failures += 1 }
}
func run(_ entry: Entry, _ expected:Int, _ label:String, _ compare:Bool = true) {
    let first = entry.images!.first!
    let table = Table(data:[Section(entries:[Entry(images:nil),entry]),Section(entries:[Entry(images:["other"])])])
    loader.calls = []
    table.willDisplay(Path(section:0,row:0))
    let actual = loader.calls[0]
    check(loader.calls.count == 2 && loader.calls[1].0.lastPathComponent == "other","next section")
    check(actual.0.lastPathComponent == first && actual.1 == CGFloat(expected)*UIScreen.main.scale,label)
    if compare {
        let shown = visible(entry,first,390)
        check(loader.key(actual) == loader.key(shown),label+" key")
        check(loader.key(actual) == loader.key(visible(entry,first,844)),label+" rotated")
        print(label,actual.1,shown.1,"px; distinct keys",Set([loader.key(actual),loader.key(shown)]).count)
    }
}
let portrait = Entry(images:["legacy","other"])
run(portrait,280,"unmeasured")
BearyStripDimsCache.record(key:"legacy",size:CGSize(width:1,height:2))
run(portrait,119,"measured")
run(Entry(images:["legacy"],imgDims:["legacy":[0,1]]),119,"invalid dims")
run(Entry(images:["legacy"],imgDims:["legacy":[2,1]]),432,"stored precedence")
run(Entry(images:["other"]),280,"reuse")
UIScreen.main.scale = 2
run(portrait,119,"scale")
for layout in [BearyImageLayout.grid,.carousel] {
    BearyImageLayout.current = layout
    run(portrait,280,"non-row",false)
    run(Entry(images:["legacy"],imgDims:["legacy":[10,1]]),480,"non-row stored",false)
}
BearyImageLayout.current = .row
BearyConnectivity.isConstrained = true
run(portrait,280,"constrained",false)
check(visible(portrait,"legacy",390).0 != loader.calls[0].0,"different URL excluded")
BearyConnectivity.isConstrained = false
BearyConnectivity.isOffline = true
run(portrait,280,"offline",false)
BearyConnectivity.isOffline = false
loader.calls = []
Table(data:[Section(entries:[portrait,Entry(images:["locked"],isFaceLocked:true)]),
            Section(entries:[Entry(images:["bundle"])])]).willDisplay(Path(section:0,row:0))
check(loader.calls.isEmpty,"locked + unresolvable")
var keys = Set<NSString>()
for index in 0..<300 {
    let name = "probe\(index)"
    let e = Entry(images:[name])
    BearyStripDimsCache.record(key:name,size:CGSize(width:1,height:2))
    loader.calls = []
    Table(data:[Section(entries:[portrait,e])]).willDisplay(Path(section:0,row:0))
    keys.insert(loader.key(loader.calls[0]))
    keys.insert(loader.key(visible(e,name,390)))
}
print("300 synthetic adjacent/visible pairs, distinct decode keys",keys.count)
check(keys.count == 300,"matched row keys")
exit(failures == 0 ? 0 : 1)
'''
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp,'main.swift').write_text(swift)
    subprocess.run(['swiftc','-swift-version','5','main.swift','-o','probe'],cwd=tmp,check=True)
    raise SystemExit(subprocess.run(['./probe'],cwd=tmp,timeout=30).returncode)
