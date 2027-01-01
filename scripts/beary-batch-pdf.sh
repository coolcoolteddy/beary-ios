#!/usr/bin/env bash
set -euo pipefail
: "${BEARY_PDF_DERIVED:?isolated output required}"
[[ "$BEARY_PDF_DERIVED" == "$RUNNER_TEMP/build-pdf-native" && ! -e "$BEARY_PDF_DERIVED" ]] || exit 1
# Never reuse any simulator that has general screenshot fixtures or user data.
# Create an independently identified, empty device; clean up only that new ID.
bounded() { python3 scripts/run-bounded-ci-command.py "$@"; }
read -r RUNTIME DEVICE_TYPE < <(bounded 30 xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(r+" "+v["deviceTypeIdentifier"] for r,vs in d.items() if ".iOS-" in r for v in vs if v.get("isAvailable") and v.get("name","").startswith("iPhone") and v.get("deviceTypeIdentifier")))')
test -n "$RUNTIME" && test -n "$DEVICE_TYPE"
PDF_DEVICE=$(bounded 45 xcrun simctl create "Beary-PDF-Acceptance-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}" "$DEVICE_TYPE" "$RUNTIME")
[[ "$PDF_DEVICE" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]
cleanup_pdf() {
  status=$?
  trap - EXIT
  if (( status != 0 )); then
    bounded 20 xcrun simctl list devices available || true
  fi
  bounded 20 xcrun simctl shutdown "$PDF_DEVICE" || true
  bounded 20 xcrun simctl delete "$PDF_DEVICE" || exit 1
  exit "$status"
}
trap cleanup_pdf EXIT
set -o pipefail
# Preboot explicitly; Xcode's internal launch negotiation has no
# reliable deadline before an XCTest method actually starts.
echo "Booting dedicated PDF simulator: $PDF_DEVICE"
bounded 120 xcrun simctl bootstatus "$PDF_DEVICE" -b
DESTINATION="platform=iOS Simulator,id=$PDF_DEVICE,arch=$(uname -m)"
bounded 420 xcodebuild -project ios/App/App.xcodeproj -scheme BearyScreenshotTests -configuration Debug -destination "$DESTINATION" CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO build-for-testing -derivedDataPath "$BEARY_PDF_DERIVED"
XCTESTRUN=$(find "$BEARY_PDF_DERIVED/Build/Products" -name '*.xctestrun' -print -quit)
test -f "$XCTESTRUN"
python3 - "$XCTESTRUN" "$PDF_DEVICE" <<'PY'
import plistlib, sys
path, device = sys.argv[1:]
with open(path, "rb") as f:
    root = plistlib.load(f)
targets = [t for c in root.get("TestConfigurations", []) for t in c.get("TestTargets", []) if t.get("BlueprintName") == "BearyScreenshotTests"]
if not targets:
    targets = [v for k, v in root.items() if k == "BearyScreenshotTests" and isinstance(v, dict)]
if not targets:
    raise SystemExit("PDF acceptance UI test runner missing")
for target in targets:
    env = target.setdefault("EnvironmentVariables", {})
    env["BEARY_PDF_NATIVE_ACCEPTANCE"] = device
with open(path, "wb") as f:
    plistlib.dump(root, f)
PY
echo "Starting single native PDF acceptance"
bounded 360 xcodebuild -test-timeouts-enabled YES -default-test-execution-time-allowance 300 -maximum-test-execution-time-allowance 300 -xctestrun "$XCTESTRUN" -destination "$DESTINATION" -only-testing:BearyScreenshotTests/BearyScreenshotTests/testPDFNativeOrdinaryRenderAndFileExport -parallel-testing-enabled NO -resultBundlePath "$BEARY_PDF_DERIVED/PDFNative.xcresult" test-without-building
# A missing opt-in must not turn the dedicated acceptance into a green skip.
bounded 30 xcrun xcresulttool get test-results summary --path "$BEARY_PDF_DERIVED/PDFNative.xcresult" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d["passedTests"] == 1 and d["failedTests"] == 0 and d["skippedTests"] == 0 else 1)'
