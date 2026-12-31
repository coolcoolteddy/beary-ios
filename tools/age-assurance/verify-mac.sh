#!/bin/bash
set -euo pipefail
umask 077
[[ $(uname -s) == Darwin ]] || { echo "HOLD Mac required"; exit 2; }
unset OTHER_SWIFT_FLAGS SWIFT_ACTIVE_COMPILATION_CONDITIONS XCODE_XCCONFIG_FILE
# Explicit offline-only host build, independent of simulator runs.
if [[ $# == 2 && $1 == --release-offline ]]; then
    [[ $2 == /* && -d "$2/checkouts" && -x /usr/bin/sandbox-exec ]] || exit 2
    cache=$2
    cd "$(dirname "$0")/../.."
    git rev-parse HEAD
    git diff --exit-code HEAD -- ios/App tools/age-assurance scripts/test-age-assurance-contract.py
    python3 -B scripts/test-age-assurance-contract.py
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/dar-release.XXXXXXXX")"
    echo "$scratch"
    # Use only an expendable copy of the prewarmed cache. No fallback to a network build.
    ditto "$cache" "$scratch/packages"
    args=(-project ios/App/App.xcodeproj -scheme App -configuration Release
        -destination generic/platform=iOS -derivedDataPath "$scratch/dd"
        -clonedSourcePackagesDirPath "$scratch/packages"
        -disableAutomaticPackageResolution -skipPackageUpdates
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=)
    offline() {
        /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' /usr/bin/xcodebuild "${args[@]}" "$@"
    }
    offline -showBuildSettings -json > "$scratch/settings.json"
    binary="$(python3 -B tools/age-assurance/release.py "$scratch/settings.json" "$scratch/dd")"
    offline build > "$scratch/build.log" 2>&1 || { echo "HOLD see local build.log"; exit 1; }
    [[ -f "$binary" && ! -d "$(dirname "$binary")/_CodeSignature" ]] || exit 1
    xcrun otool -L "$binary" > "$scratch/linked.txt"
    if grep -Fq DeclaredAgeRange "$scratch/linked.txt"; then exit 1; fi
    python3 -B tools/age-assurance/release.py "$scratch/settings.json" "$scratch/dd" --compiled
    echo "App Release unsigned build passed with DAR disabled"
    exit 0
fi
[[ $# == 1 && $1 =~ ^com\.apple\.CoreSimulator\.SimRuntime\.iOS-([0-9]+)-([0-9]+)(-[0-9]+)?$ ]] || exit 2
major=${BASH_REMATCH[1]}
minor=${BASH_REMATCH[2]}
model=iPhone-16
if (( major == 17 )); then model=iPhone-15
elif (( major < 27 || (major == 27 && minor < 3) )); then exit 2; fi
root="$(cd "$(dirname "$0")" && pwd -P)"
cd "$root/../.."
git rev-parse HEAD
git diff --exit-code HEAD -- ios/App tools/age-assurance scripts/test-age-assurance-contract.py
python3 -B scripts/test-age-assurance-contract.py
scratch="$(mktemp -d "${TMPDIR:-/tmp}/dar.XXXXXXXX")"
echo "$scratch"
xcodebuild -version
xcrun swiftc --version
scan_members() {
    local group="$1" floor="$2" early="$3" version="$4" names="$5"
    local log="$out/$group-early.txt"
    local source="$root/SDKMembers.swift"
    echo "$sdk $group: positive at $floor, expected availability diagnostic at $early"
    xcrun --sdk "$sdk" swiftc "${opts[@]}" -swift-version 6 -typecheck -D "$group" \
        -target "$arch-apple-ios$floor$suffix" "$source"
    if xcrun --sdk "$sdk" swiftc "${opts[@]}" -swift-version 6 -typecheck -D "$group" \
        -target "$arch-apple-ios$early$suffix" "$source" >"$log" 2>&1; then
        echo "HOLD: unexpected lower-target success ($group)"; return 1
    fi
    cat "$log"
    if ! grep -E "error: .*($names).*only available in iOS $version or newer" "$log" >/dev/null ||
        grep 'error: ' "$log" | grep -Ev "only available in iOS $version or newer" >/dev/null; then
        echo "HOLD: unexpected availability diagnostics ($group)"; return 1
    fi
}
for sdk in iphoneos iphonesimulator; do
    arch=arm64; suffix=
    if [[ "$sdk" == iphonesimulator ]]; then arch="$(uname -m)"; suffix=-simulator; fi
    path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    out="$scratch/$sdk"
    mkdir -p "$out"
    opts=(-sdk "$path" -parse-as-library -module-cache-path "$out/cache" -no-color-diagnostics)
    scan_members SCAN_BASE 26.0 17.0 '26(\.0)?' 'AgeRangeService|Response|requestAgeRange'
    scan_members SCAN_ELIGIBILITY 26.2 26.0 '26\.2' 'isEligibleForAgeFeatures'
    scan_members SCAN_REGULATION 26.4 26.2 '26\.4' 'requiredRegulatoryFeatures|RegulatoryFeature|declaredAgeRangeRequired'

    xcrun --sdk "$sdk" --show-sdk-version
    units=(ios/App/App/BearyAgeAssurance.swift ios/App/App/BearyDeclaredAgeAdapter.swift)
    for mode in normal check; do
        extra=(-swift-version 5)
        if [[ $mode == check ]]; then extra+=(-D BEARY_DAR_SDK_CHECK); fi
        xcrun --sdk "$sdk" swiftc "${opts[@]}" -typecheck -target "$arch-apple-ios17.0$suffix" "${extra[@]}" "${units[@]}"
    done
    if [[ $sdk == iphoneos ]]; then
        xcrun --sdk "$sdk" swiftc "${opts[@]}" -typecheck -target arm64-apple-ios17.0 -swift-version 5 \
            -D BEARY_DAR_SDK_CHECK -D DEBUG -D DAR_LAB "${units[@]}" "$root/SandboxCheck.swift"
    fi
done
# No app target, provisioned services or external packages in the test graph.
pkg="$scratch/AgeLab"
t="$pkg/Tests/AgeLabTests"
mkdir -p "$t" "$pkg/Sources/AgeLab"
echo 'public enum AgeLab {}' > "$pkg/Sources/AgeLab/AgeLab.swift"
cat > "$pkg/Package.swift" <<'END'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "AgeLab", platforms: [.iOS(.v17)],
    products: [.library(name: "AgeLab", targets: ["AgeLab"])],
    targets: [.target(name: "AgeLab"), .testTarget(name: "AgeLabTests", dependencies: ["AgeLab"])])
END
cp ios/App/App/{BearyAgeAssurance,BearyDeclaredAgeAdapter,BearyAppLockScene,BearyBroadcast}.swift "$t/"
cp ios/App/BearyCoreTests/{BearyAgeAssuranceTests,BearyAppLockSceneTests}.swift "$t/"
cat > "$t/DisabledTests.swift" <<'END'
import XCTest
final class DisabledTests: XCTestCase {
    @MainActor func testAppFactoryDisabled() async {
        XCTAssertNil(BearyAgeServiceFactory.make())
    }
}
END
cd "$pkg"
id="$(xcrun simctl create "AgeLab-$(uuidgen)" "com.apple.CoreSimulator.SimDeviceType.$model" "$1")"
[[ $id =~ ^[0-9A-Fa-f-]{36}$ ]] || exit 2
trap 'xcrun simctl shutdown "$id" 2>/dev/null || true; xcrun simctl delete "$id" || exit 2' EXIT
xcodebuild -scheme AgeLab -destination "platform=iOS Simulator,id=$id" -derivedDataPath "$scratch/dd" \
    -skipPackageUpdates -disableAutomaticPackageResolution -parallel-testing-enabled NO \
    -only-testing:AgeLabTests/BearyAgeAssuranceTests -only-testing:AgeLabTests/DisabledTests \
    -only-testing:AgeLabTests/BearyAppLockManagerTests/testAgePresentationRequiresCurrentUncoveredUnlockedWindow \
    -resultBundlePath "$scratch/tests.xcresult" CODE_SIGNING_ALLOWED=NO test
xcrun xcresulttool get test-results tests --path "$scratch/tests.xcresult" > "$scratch/tests.json"
python3 -B "$root/results.py" "$scratch/tests.json"
