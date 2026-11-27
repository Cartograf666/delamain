#!/bin/sh
# S4 checks without a host or a server: the build, the parity of LiveState / windows / camera with the page's own code
# (s4-state-parity.mjs, plus each perturbation failing), and the HUD over the S1 test card through the S1 dump path.
# Usage: viz/saver/tests/s4-offscreen.sh [dump dir]. The HUD dumps go to the dump dir (default: a temp directory).
set -u
cd "$(dirname "$0")/../.." || exit 2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s4-offscreen.XXXXXX") || exit 2
shots=${1:-$tmp}
mkdir -p "$shots"
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

echo "== build"
if ./build.sh > "$tmp/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$tmp/build.log"; fi
if grep "warning: " "$tmp/build.log" | grep -q "saver/"; then fail "no compiler warnings in saver/"; grep "warning: " "$tmp/build.log" | head; else pass "no compiler warnings in saver/"; fi

echo "== parity with the page (node vm)"
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13 -module-name DelamainLive"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal"
# shellcheck disable=SC2086
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-dump.swift -o "$tmp/s4-dump" > "$tmp/dump.log" 2>&1 || { fail "compile s4-dump"; tail -20 "$tmp/dump.log"; }
if node saver/tests/s4-state-parity.mjs --bin "$tmp/s4-dump"; then pass "s4-state-parity"; else fail "s4-state-parity"; fi
for p in state heat windows camera alerts project; do
  if node saver/tests/s4-state-parity.mjs --bin "$tmp/s4-dump" --perturb "$p" > "$tmp/perturb-$p.log" 2>&1; then
    fail "perturb=$p is caught"; else pass "perturb=$p is caught: $(grep -m1 '^FAIL' "$tmp/perturb-$p.log" | cut -c1-140)"; fi
done

echo "== HUD over the S1 card"
# shellcheck disable=SC2086
if swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s4-hud.swift -o "$tmp/s4-hud" > "$tmp/hud.log" 2>&1; then
  if "$tmp/s4-hud" . "$shots"; then pass "s4-hud"; else fail "s4-hud"; fi
else fail "compile s4-hud"; tail -20 "$tmp/hud.log"; fi

echo
if [ "$fails" -eq 0 ]; then echo "S4 OFFSCREEN: ALL PASS"; else echo "S4 OFFSCREEN: $fails FAILED"; fi
rm -rf "$tmp"
[ "$fails" -eq 0 ]
