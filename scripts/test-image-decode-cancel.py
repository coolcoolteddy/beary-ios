"""Run on macOS with python3 scripts/test-image-decode-cancel.py [--sanitize=thread].
--check only validates source shape and assembles the native fixture.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

scripts = Path(__file__).resolve().parent
source = (scripts.parent / "ios/App/App/BearyNativeImageLoading.swift").read_text(encoding="utf8")


def section(start, stop):
    i = source.index(start)
    return source[i:source.index(stop, i)]


load = source[source.index("    @discardableResult\n    func loadDetailed("):]
live = "inFlight[key] === entry"
assert load.count(live) >= 5
assert "guard inFlight[key] === entry, !entry.subscribers.isEmpty else {" in load
assert "let active = inFlight[key] === entry && !entry.subscribers.isEmpty" in load
assert load.count("guard stillRequested()") == 3
assert load.count("Self.networkDecodeSemaphore.signal()") == 1
assert "defer { Self.networkDecodeSemaphore.signal() }" in load
assert "if !active { cancelRawData(key: rawKey, id: rawId) }" in load
assert "guard self.inFlight[key] === entry, !entry.subscribers.isEmpty else { return }\n                            self.storeMemory" in load

# Keep the real table, proxy, delivery, generation, memory cache and entire loadDetailed.
# Insert a rendezvous immediately before wait so a weak entry dropping cannot fake a pass.
wait = "Self.networkDecodeSemaphore.wait()"
assert load.count(wait) == 1
fixture = "".join([
    section("    private final class MemoryImage", "    private let session: URLSession"),
    section("    private let generationLock", "    /// 账号隔离 4"),
    section("    private static let diskAndDecodeQueue", "    init(session: URLSession"),
    section("    private func memoryKey(", "    /// S10"),
    section("    func cachedImage(", "    /// 缓存优先"),
    section("    private let inFlightLock", "    /// B4：原始字节在途表"),
    section("    private final class CoalescedImageTask", "    /// 审计 22/23 项：批量"),
    section("    private func cancelInFlight(key:", "    /// 带失败原因的加载"),
    load.replace(wait, "self.beforeWait.signal()\n                            " + wait)
])
template = (scripts / "ImageDecodeCancelTests.swift").read_text(encoding="utf8")
assert template.endswith("    // INSERT LOADER\n}\n")
tests = template.removesuffix("    // INSERT LOADER\n}\n") + fixture
assert tests.count("{") == tests.count("}")
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    (root / "Package.swift").write_text("""// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "DecodeCancel", platforms: [.macOS(.v13)],
    targets: [.testTarget(name: "DecodeCancelTests", path: "Tests")])
""", encoding="utf8")
    (root / "Tests").mkdir()
    (root / "Tests/DecodeCancelTests.swift").write_text(tests, encoding="utf8")
    if "--check" in sys.argv:
        print("Source checks and fixture assembly only. XCTest not run.")
    else:
        subprocess.run(["swift", "test", *sys.argv[1:]], cwd=root, check=True)
