#!/usr/bin/env bash
set -euo pipefail
PKG=com.flymagdyy.ayah
SHOTS=shots
mkdir -p "$SHOTS"
pip install --quiet pillow >/dev/null 2>&1 || true

fail() { echo "FAIL: $*"; adb logcat -d | grep -i "FATAL EXCEPTION" -A 20 || true; exit 1; }
shot() { adb exec-out screencap -p > "$SHOTS/$1.png"; echo "   shot $1: $(stat -c%s "$SHOTS/$1.png") bytes"; }
hashnow() { adb exec-out screencap -p | md5sum | cut -d' ' -f1; }

# region_mean <file> <top-fraction> <bottom-fraction>
region_mean() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
from PIL import Image
f, a, b = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
im = Image.open(f).convert('RGB')
w, h = im.size
crop = im.crop((0, int(h*a), w, int(h*b))).resize((8, 4))
px = list(crop.getdata())
print(round(sum(sum(p) for p in px) / (len(px) * 3)))
PY
}

tap_until_change() {
  local label=$1; shift
  local prev; prev=$(hashnow)
  local y
  for y in "$@"; do
    echo "   tapping ($label) at x=540 y=$y"
    adb shell input tap 540 "$y"
    sleep 6
    if [ "$(hashnow)" != "$prev" ]; then echo "   -> screen changed"; return 0; fi
    echo "   -> nothing changed"
  done
  return 1
}

# taps until the screen looks like the player page (cream at the top, no cover photo)
tap_until_player() {
  local y
  for y in "$@"; do
    echo "   tapping (mini player) at x=540 y=$y"
    adb shell input tap 540 "$y"
    sleep 6
    adb exec-out screencap -p > /tmp/probe.png
    local m; m=$(region_mean /tmp/probe.png 0.08 0.20)
    echo "   -> top region brightness $m"
    if [ "$m" -gt 150 ]; then echo "   -> player page is open"; return 0; fi
  done
  return 1
}

adb wait-for-device
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true

echo "== device: Android $(adb shell getprop ro.build.version.release) / API $(adb shell getprop ro.build.version.sdk) / $(adb shell getprop ro.product.cpu.abi)"
echo "== installing"
adb install -r out/ayah.apk || fail "adb install returned non-zero"
adb shell pm list packages | grep -q "$PKG" || fail "package not installed"

echo "== launching"
adb shell am start -W -n "$PKG/.MainActivity" || fail "am start failed"
sleep 14
adb shell pidof "$PKG" > /dev/null || fail "app process died right after launch"
shot 01-home

echo "== step 1: home -> section page"
tap_until_change section 700 760 820 || fail "could not open a section from the home screen"
shot 02-section

echo "== step 2: start the first ayah, staying on the list"
tap_until_change playing 1300 1250 1350 1200 1400 || fail "could not start an ayah from the list"
sleep 4
shot 03-playing
BOTTOM=$(region_mean "$SHOTS/03-playing.png" 0.90 0.98)
echo "   bottom region brightness with playback running: $BOTTOM"
if [ "$BOTTOM" -gt 110 ]; then fail "no docked player visible at the bottom of the list"; fi
echo "   -> docked player is present"

echo "== step 3: open the full player from the docked player"
tap_until_player 1340 1300 1380 1260 1420 || fail "tapping the docked player did not open the player page"
shot 04-player

echo "== step 4: pause and resume from the player"
tap_until_change pause 1530 1580 1480 || echo "   (pause tap did not change the screen)"
sleep 3
shot 05-player-paused

echo "== media session"
adb shell dumpsys media_session 2>/dev/null | grep -iE "package=$PKG|state=PlaybackState" | head -6 || true

adb shell pidof "$PKG" > /dev/null || fail "app process died during the walkthrough"
if adb logcat -d | grep -qi "FATAL EXCEPTION"; then fail "crash in logcat"; fi

python3 - "$SHOTS" <<'PY'
import sys, os, hashlib
d = sys.argv[1]
files = sorted(f for f in os.listdir(d) if f.endswith('.png'))
h = {}
for f in files:
    p = os.path.join(d, f)
    size = os.path.getsize(p)
    h[f] = hashlib.md5(open(p, 'rb').read()).hexdigest()
    print(f"{f}: {size} bytes")
    if size < 30000:
        print(f"FAIL: {f} is too small - looks blank"); sys.exit(1)
for a, b in [('01-home.png','02-section.png'), ('02-section.png','03-playing.png'), ('03-playing.png','04-player.png')]:
    if h.get(a) == h.get(b):
        print(f"FAIL: {a} and {b} are identical"); sys.exit(1)
print("OK: home, section, list-with-playback and player are all distinct, non-blank screens")
PY

echo "== app log tail"
adb logcat -d | grep -iE "flutter|ayah|ExoPlayer" | tail -20 || true
echo "EMULATOR TEST PASSED"
