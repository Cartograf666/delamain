#!/bin/sh
# S5 checks without a host or a server: the build, the parity of the taxi / traffic / arrival port with the page's own
# runtime.js, flight.js and lighting.js (s5-sim-parity.mjs), each perturbation of an input and each mutation of the port
# failing it. Usage: viz/saver/tests/s5-offscreen.sh. Exit 0 = all pass, 1 = a check failed, 3 = incomplete (no node or swiftc).
set -u
cd "$(dirname "$0")/../.." || exit 2
command -v node > /dev/null && command -v swiftc > /dev/null || { echo "S5 OFFSCREEN: INCOMPLETE (node and swiftc are needed)"; exit 3; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/s5-offscreen.XXXXXX") || exit 2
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
swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s5-dump.swift -o "$tmp/s5-dump" > "$tmp/dump.log" 2>&1 || { fail "compile s5-dump"; tail -20 "$tmp/dump.log"; }
if grep -q "warning: " "$tmp/dump.log"; then fail "no compiler warnings in s5-dump"; grep "warning: " "$tmp/dump.log" | head; fi
if node saver/tests/s5-sim-parity.mjs --bin "$tmp/s5-dump"; then pass "s5-sim-parity"; else fail "s5-sim-parity"; fi
for p in plan arrival line sign; do
  if node saver/tests/s5-sim-parity.mjs --bin "$tmp/s5-dump" --perturb "$p" > "$tmp/perturb-$p.log" 2>&1; then
    fail "perturb=$p is caught"; else pass "perturb=$p is caught: $(grep -m1 '^FAIL' "$tmp/perturb-$p.log" | cut -c1-160)"; fi
done

echo "== mutations of the port: a copy of saver/ with one line changed must fail the parity"
# name | file under saver/ | perl substitution
mutate() {
  rm -rf "$tmp/m"; mkdir -p "$tmp/m"; cp -R saver "$tmp/m/saver"
  perl -0pi -e "$3" "$tmp/m/saver/$2"
  if cmp -s "saver/$2" "$tmp/m/saver/$2"; then fail "mutation=$1 applies to saver/$2"; return; fi
  # shellcheck disable=SC2086
  (cd "$tmp/m" && swiftc $flags $frameworks saver/*.swift saver/metal/*.swift saver/tests/s5-dump.swift -o s5-dump) > "$tmp/m.log" 2>&1 \
    || { fail "mutation=$1 compiles"; tail -5 "$tmp/m.log"; return; }
  if node saver/tests/s5-sim-parity.mjs --bin "$tmp/m/s5-dump" > "$tmp/mutation-$1.log" 2>&1; then
    fail "mutation=$1 is caught"; else pass "mutation=$1 is caught: $(grep -m1 '^FAIL' "$tmp/mutation-$1.log" | cut -c1-160)"; fi
}
mutate arc-max metal/Flight.swift 's/arcMax = 170\.0/arcMax = 165.0/'
mutate landing-gain metal/Aquarium.swift 's/landingGain = 0\.5,/landingGain = 0.55,/'
mutate slot-pick metal/Aquarium.swift 's/return c\[Int\(live\.rand\(\) \* Double\(c\.count\)\)\]\.pad/return c[c.count - 1 - Int(live.rand() * Double(c.count))].pad/'
mutate rng-order metal/Aquarium.swift 's/let h = rnd\(0, 6\.28\), ph = rnd\(0, 6\.28\)/let ph = rnd(0, 6.28), h = rnd(0, 6.28)/'
mutate bank metal/Aquarium.swift 's/turn \* 1\.4\)/turn * 1.5)/'
mutate cargo-px metal/Aquarium.swift 's/cargoPx = \[26\.0, 31, 35\]/cargoPx = [26.0, 31, 36]/'

echo
if [ "$fails" -eq 0 ]; then echo "S5 OFFSCREEN: ALL PASS"; else echo "S5 OFFSCREEN: $fails FAILED"; fi
rm -rf "$tmp"
[ "$fails" -eq 0 ] || exit 1
