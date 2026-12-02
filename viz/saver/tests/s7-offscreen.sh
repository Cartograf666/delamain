#!/bin/sh
# S7 checks without a host or a server (METAL-PORT.md, section 4.2 S7): the build; the parity of Celebrations.swift and
# DistrictWork.swift with the page's own modules (s7-parity.mjs, plus each mutation of the port failing); the frozen frame
# of a working district at levels 0-3, WebGL (s7-capture-ref.cjs) vs Metal (s7-frame.swift): compare.py --kind live on
# the district's crop plus the work layer check (s7-work-check.py), and the shader mutations it must catch.
# Usage: viz/saver/tests/s7-offscreen.sh [shots dir] [--ref <dir>]. Exit 0 all pass, 1 a failure, 3 the frame not run
# (no Playwright and no --ref).
set -u
cd "$(dirname "$0")/../.." || exit 2
shots="" ref=""
while [ $# -gt 0 ]; do
  case "$1" in --ref) ref=$2; shift;; -*) echo "unknown argument $1"; exit 2;; *) shots=$1;; esac
  shift
done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s7-offscreen.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0; notrun=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
skip() { echo "NOT RUN $1"; notrun=$((notrun + 1)); }
flags="-O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13 -module-name DelamainLive"
frameworks="-framework ScreenSaver -framework QuartzCore -framework AppKit -framework CoreImage -framework IOKit -framework Metal"
res=build/DelamainLive.saver/Contents/Resources
# The frozen frame: Dolya (main plot ground 1516.4, 460.8) at the closest zoom, 5300 ms, levels 0-3.
view=6,1415,385 T=5300 project=/fixture/dolya

echo "== build"
if ./build.sh > "$tmp/build.log" 2>&1; then pass "build.sh"; else fail "build.sh"; tail -30 "$tmp/build.log"; fi
if grep "warning: " "$tmp/build.log" | grep -q "saver/"; then fail "no compiler warnings in saver/"; grep "warning: " "$tmp/build.log" | head; else pass "no compiler warnings in saver/"; fi

echo "== parity with the page (node vm)"
# shellcheck disable=SC2086
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-dump.swift -o "$tmp/s7-dump" > "$tmp/dump.log" 2>&1 || { fail "compile s7-dump"; tail -20 "$tmp/dump.log"; }
if node saver/tests/s7-parity.mjs --bin "$tmp/s7-dump" > "$tmp/parity.log" 2>&1; then pass "s7-parity: $(grep -c '^PASS' "$tmp/parity.log") checks"
else fail "s7-parity"; grep -v '^PASS' "$tmp/parity.log" | head -20; fi

echo "== mutations of the port: a copy of saver/ with one line changed must fail the parity"
# name | file under saver/ | perl substitution
mutate() {
  rm -rf "$tmp/m"; mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"
  perl -0pi -e "$3" "$tmp/m/saver/$2"
  if cmp -s "saver/$2" "$tmp/m/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return; fi
  # shellcheck disable=SC2086
  (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-dump.swift -o s7-dump) > "$tmp/m.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m.log"; return; }
  if node saver/tests/s7-parity.mjs --bin "$tmp/m/s7-dump" > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught"; else pass "mutation=$1 is caught: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-140)"; fi
}
mutate min-burst-gap metal/Celebrations.swift 's/minBurstGap = 340\.0/minBurstGap = 341.0/'
mutate pass-gain metal/Celebrations.swift 's/\(1200, 0\.8\)/(1200, 0.81)/'
mutate peony-count metal/Celebrations.swift 's/"peony": Recipe\(n: 46,/"peony": Recipe(n: 47,/'
mutate budget metal/Celebrations.swift 's/particleBudget = 1500/particleBudget = 1400/'
mutate work-share metal/DistrictWork.swift 's/static let share = \[0, 0\.14, 0\.32, 0\.58\]/static let share = [0, 0.14, 0.32, 0.59]/'
mutate work-level metal/DistrictWork.swift 's/return Int\(max\(0, min\(3, /return Int(max(0, min(2, /'

echo "== frozen frame: a working district at levels 0-3, WebGL vs Metal"
if [ -z "$ref" ]; then
  pw=${NODE_PATH:-$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules}
  if [ -d "$pw/playwright" ]; then
    if NODE_PATH=$pw node saver/tests/s7-capture-ref.cjs "$tmp/ref" "$view" "$T" "$project" > "$tmp/ref.log" 2>&1; then ref=$tmp/ref; pass "WebGL reference captured"
    else fail "WebGL reference captured"; tail -10 "$tmp/ref.log"; fi
  else skip "WebGL reference: no Playwright (set NODE_PATH or pass --ref)"; fi
fi
# shellcheck disable=SC2086
if ! swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-frame.swift -o "$tmp/s7-frame" > "$tmp/frame.log" 2>&1; then
  fail "compile s7-frame"; tail -20 "$tmp/frame.log"
elif "$tmp/s7-frame" "$res" saver/tests/fixtures/city.json "$tmp/metal" "$view" "$T" "$project" > "$tmp/metal.log" 2>&1; then
  pass "Metal frames rendered: $(grep -c wrote "$tmp/metal.log") levels"
  if [ -n "$ref" ]; then
    if python3 saver/tests/s7-work-check.py "$ref" "$tmp/metal" "$tmp/crop" > "$tmp/work.log" 2>&1; then pass "work layer (s7-work-check)"; else fail "work layer (s7-work-check)"; fi
    sed 's/^/  /' "$tmp/work.log"
    if python3 saver/tests/compare.py "$tmp/crop/ref" "$tmp/crop/metal" "$tmp/compare" --kind live --sheet "$tmp/compare/sheet.png" > "$tmp/compare.log" 2>&1; then
      pass "district crop, live thresholds: $(tail -1 "$tmp/compare.log")"; else fail "district crop, live thresholds"; fi
    grep -E '^(PASS|FAIL) ' "$tmp/compare.log" | sed 's/^/  /'
    # render mutations: Static.metal in a copy of the resources, a Swift file in a copy of saver/; the work layer check must fail
    framemut() {
      rm -rf "$tmp/res" "$tmp/m" "$tmp/mut"; bin=$tmp/s7-frame mres=$res
      case "$2" in
        *.metal) cp -R "$res" "$tmp/res"; mres=$tmp/res; orig=saver/metal/$2; copy=$tmp/res/$2;;
        *) mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"; bin=$tmp/m/s7-frame; orig=saver/metal/$2; copy=$tmp/m/saver/metal/$2;;
      esac
      perl -0pi -e "$3" "$copy"
      if cmp -s "$orig" "$copy"; then fail "mutation=$1 applies to $2"; return; fi
      # shellcheck disable=SC2086
      [ "$bin" = "$tmp/s7-frame" ] || (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s7-frame.swift -o s7-frame) > "$tmp/m.log" 2>&1 \
        || { fail "mutation=$1 compiles"; return; }
      "$bin" "$mres" saver/tests/fixtures/city.json "$tmp/mut" "$view" "$T" "$project" > /dev/null 2>&1 || { fail "mutation=$1 renders"; return; }
      if python3 saver/tests/s7-work-check.py "$ref" "$tmp/mut" "$tmp/mutcrop" > "$tmp/mutation-$1.log" 2>&1; then fail "mutation=$1 is caught"
      else pass "mutation=$1 is caught: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-150)"; fi
    }
    framemut halo-gain Static.metal 's/in\.col \* 0\.2 \* exp/in.col * 0.1 * exp/'
    framemut halo-size Static.metal 's/(work_halo_vs.*?const float size = )5\.0;/${1}3.0;/s'
    framemut no-work-windows StaticScene.swift 's/\n        workWindows\(e, target, frame: frame, ring: ring\)\n/\n/'
    framemut no-halo StaticScene.swift 's/guard target == \.main else \{ return \}/return/'
    if [ -n "$shots" ]; then
      mkdir -p "$shots/ref" "$shots/metal"
      cp "$ref"/work-L*.png "$shots/ref/"; cp "$tmp/metal"/work-L*.png "$shots/metal/"
      cp -R "$tmp/crop" "$shots/crop"; cp "$tmp/compare/sheet.png" "$shots/sheet.png" 2>/dev/null
      cp "$tmp/work.log" "$tmp/compare.log" "$shots/" 2>/dev/null
    fi
  fi
else fail "Metal frames rendered"; tail -10 "$tmp/metal.log"; fi

echo
if [ "$fails" -gt 0 ]; then echo "S7 OFFSCREEN: $fails FAILED"; exit 1; fi
if [ "$notrun" -gt 0 ]; then echo "S7 OFFSCREEN: INCOMPLETE ($notrun not run)"; exit 3; fi
echo "S7 OFFSCREEN: ALL PASS"
