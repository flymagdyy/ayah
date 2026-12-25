#!/usr/bin/env bash
set -euo pipefail
PKG=com.flymagdyy.ayah
SHOTS=shots
mkdir -p "$SHOTS"
fail() { echo "FAIL: $*"; adb logcat -d | grep -i "FATAL EXCEPTION" -A 15 || true; exit 1; }

adb wait-for-device
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true

echo "== device: $(adb shell getprop ro.build.version.release) / API $(adb shell getprop ro.build.version.sdk) / $(adb shell getprop ro.product.cpu.abi)"
echo "== installing"
adb install -r out/ayah.apk || fail "adb install returned non-zero"
adb shell pm list packages | grep -q "$PKG" || fail "package not installed"

echo "== launching"
adb shell am start -W -n "$PKG/.MainActivity" || fail "am start failed"
sleep 12
adb shell pidof "$PKG" > /dev/null || fail "app process died right after launch"
adb shell dumpsys activity activities | grep -E "mResumedActivity|topResumedActivity" | head -3

shot() { adb exec-out screencap -p > "$SHOTS/$1.png"; ls -l "$SHOTS/$1.png" | awk '{print $5" bytes  "$9}'; }
shot 01-home

echo "== tap 1: hero card -> section page"
adb shell input tap 540 700
sleep 6
shot 02-section

echo "== tap 2: first ayah -> player"
adb shell input tap 540 930
sleep 10
shot 03-player

echo "== tap 3: play/pause"
adb shell input tap 540 1560
sleep 4
shot 04-player-toggle

adb shell pidof "$PKG" > /dev/null || fail "app process died during the walkthrough"
if adb logcat -d | grep -qi "FATAL EXCEPTION"; then fail "crash in logcat"; fi

python3 - "$SHOTS" <<'PY'
import sys, os, hashlib
d = sys.argv[1]
files = sorted(f for f in os.listdir(d) if f.endswith('.png'))
sizes = {f: os.path.getsize(os.path.join(d, f)) for f in files}
for f, s in sizes.items():
    print(f"{f}: {s} bytes")
    if s < 30000:
        print(f"FAIL: {f} is too small - looks blank"); sys.exit(1)
h = {f: hashlib.md5(open(os.path.join(d, f),'rb').read()).hexdigest() for f in files}
if h.get('01-home.png') == h.get('02-section.png'):
    print("FAIL: home and section screenshots are identical - the tap did not navigate"); sys.exit(1)
if h.get('02-section.png') == h.get('03-player.png'):
    print("FAIL: section and player screenshots are identical - the tap did not open the player"); sys.exit(1)
print("OK: 4 distinct non-blank screenshots")
PY

echo "== app log tail"
adb logcat -d | grep -iE "flutter|ayah" | tail -40 || true
echo "EMULATOR TEST PASSED"
