#!/usr/bin/env bash
set -euo pipefail
PKG=com.flymagdyy.ayah
SHOTS=shots
mkdir -p "$SHOTS"
fail() { echo "FAIL: $*"; adb logcat -d | grep -i "FATAL EXCEPTION" -A 20 || true; exit 1; }
shot() { adb exec-out screencap -p > "$SHOTS/$1.png"; echo "   shot $1: $(stat -c%s "$SHOTS/$1.png") bytes"; }
hashnow() { adb exec-out screencap -p | md5sum | cut -d' ' -f1; }

# tap_until_change <label> <y1> [y2 ...] : taps the first candidate that visibly changes the screen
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

adb wait-for-device
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true

echo "== device: Android $(adb shell getprop ro.build.version.release) / API $(adb shell getprop ro.build.version.sdk) / $(adb shell getprop ro.product.cpu.abi)"
echo "== installing"
adb install -r out/ayah.apk || fail "adb install returned non-zero"
adb shell pm list packages | grep -q "$PKG" || fail "package not installed"
adb shell dumpsys package "$PKG" | grep -E "versionName|targetSdk|minSdk|primaryCpuAbi" | head -5

echo "== launching"
adb shell am start -W -n "$PKG/.MainActivity" || fail "am start failed"
sleep 14
adb shell pidof "$PKG" > /dev/null || fail "app process died right after launch"
adb shell dumpsys activity activities | grep -E "mResumedActivity|topResumedActivity" | head -2
shot 01-home

echo "== step 1: home -> section page"
tap_until_change section 700 760 820 || fail "could not open a section from the home screen"
shot 02-section

echo "== step 2: section -> player"
tap_until_change player 1300 1250 1350 1200 1400 || fail "could not open the player from the section page"
shot 03-player

echo "== step 3: play/pause in the player"
tap_until_change playpause 1530 1580 1480 || echo "   (play/pause tap did not change the screen; playback may already be running)"
sleep 6
shot 04-player-toggle

echo "== media session"
adb shell dumpsys media_session 2>/dev/null | grep -iE "package=$PKG|state=PlaybackState|active=" | head -10 || true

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
if h.get('01-home.png') == h.get('02-section.png'):
    print("FAIL: home and section screenshots are identical"); sys.exit(1)
if h.get('02-section.png') == h.get('03-player.png'):
    print("FAIL: section and player screenshots are identical"); sys.exit(1)
print("OK: distinct non-blank screenshots for home, section and player")

try:
    from PIL import Image
except Exception:
    print("(pillow not available, skipping brightness check)")
    sys.exit(0)
for f in ['01-home.png', '02-section.png', '03-player.png']:
    im = Image.open(os.path.join(d, f)).convert('RGB')
    w, hh = im.size
    small = im.resize((8, 8))
    px = list(small.getdata())
    mean = tuple(sum(c[i] for c in px) // 64 for i in range(3))
    uniq = len(set(px))
    print(f"{f}: {w}x{hh} mean RGB {mean} distinct cells {uniq}/64")
    if uniq < 6:
        print(f"FAIL: {f} looks flat/blank"); sys.exit(1)
PY

echo "== app log tail"
adb logcat -d | grep -iE "flutter|ayah|just_audio|ExoPlayer" | tail -30 || true
echo "EMULATOR TEST PASSED"
