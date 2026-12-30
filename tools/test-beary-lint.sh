#!/usr/bin/env bash
# Exercise the existing diff entry in an isolated fixture, without auxiliary gates.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/change.diff" "$tmp/result"; rmdir "$tmp"' EXIT

check() {
    expected=$1
    file=$2
    shift 2
    {
        printf '+++ b/ios/App/App/%s.swift\n@@ -0,0 +40,%s @@\n' "$file" "$#"
        printf '+%s\n' "$@"
    } > "$tmp/change.diff"
    rc=0
    bash tools/beary-lint.sh --diff-file "$tmp/change.diff" "$tmp" > "$tmp/result" || rc=$?
    if [ "$rc" != "$expected" ]; then cat "$tmp/result"; exit 1; fi
}

check 1 Layout '.padding(6)' '}.padding(.vertical, 6)' \
    '}.padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 56)' \
    '.padding(0).padding(.leading, 2.5)' 'Text("A").padding(.all, 8)'
[ "$(grep -cF '[spacing]' "$tmp/result")" = 5 ]
grep -Fq 'Layout.swift:44 [spacing]' "$tmp/result"
check 0 Layout '.padding()' '.padding(.horizontal)' '.padding(.all, 0.0)' \
    '.padding(BearySpace.sm)' '.padding(.vertical, BearySpace.md)' \
    '.padding(.top, layout.rows ? 0 : 14)' '.padding(.bottom, height * 0.10)' \
    '.padding(.bottom, -6)' '.padding(6 + adjustment)' '.padding(.top, 0)' \
    '// .padding(6)' 'let example = ".padding(6)"' '/* .padding(6) */' \
    'let note = "quoted \".padding(6)\""'
check 0 BearyTwilightSurface \
    '}.padding(.vertical, 6) // beary-lint: allow Twilight compact row optical inset'
# The existing paywall layout remains untouched as context; no file-wide exemption.
{
    printf '+++ b/ios/App/App/BearyTwilightSurface.swift\n@@ -306,1 +306,2 @@\n'
    printf ' %s\n' '}.padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 56)'
    printf '+%s\n' '.padding(.vertical, BearySpace.sm)'
} > "$tmp/change.diff"
bash tools/beary-lint.sh --diff-file "$tmp/change.diff" "$tmp" > "$tmp/result"
check 0 BearyPlusPageViewController \
    'UIView.animate(withDuration: 0.8) {} // beary-lint: allow v32 定版付费页弹簧时长'
check 1 BearyTwilightSurface '}.padding(.vertical, 6)'
grep -Fq '[spacing]' "$tmp/result"
check 1 Layout '.padding(6) // beary-lint: allow'
grep -Fq '[allow]' "$tmp/result"
check 1 Layout 'UIView.animate(withDuration: 0.25) {}'
grep -Fq 'fast 0.14/micro 0.16/normal 0.25/screen 0.38' "$tmp/result"
check 0 Layout 'UIView.animate(withDuration: BearyMotion.micro) {}'
printf 'beary-lint diff fixtures passed\n'
