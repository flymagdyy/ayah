#!/usr/bin/env bash
set -euo pipefail
PKG=com.flymagdyy.ayah
SHOTS=shots
mkdir -p "$SHOTS"
pip install --quiet pillow >/dev/null 2>&1 || true

fail() { echo "FAIL: $*"; adb logcat -d | grep -i "FATAL EXCEPTION" -A 20 || true; exit 1; }
shot() { adb exec-out screencap -p > "$SHOTS/$1.png"; echo "   shot $1: $(stat -c%s "$SHOTS/$1.png") bytes"; }
hashnow() { adb exec-out screencap -p | md5sum | cut -d' ' -f1; }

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

# prints "<state> <position_ms>" from the media session of our package
ms_info() {
  adb shell dumpsys media_session 2>/dev/null | python3 -c "
import sys,re
t=sys.stdin.read()
m=re.findall(r'state=PlaybackState \{state=(\d+), position=(\d+)', t)
print(m[0][0], m[0][1]) if m else print('none 0')
"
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

tap_until_player() {
  local y
  for y in "$@"; do
    echo "   tapping (docked player) at x=540 y=$y"
    adb shell input tap 540 "$y"
    sleep 6
    adb exec-out screencap -p > /tmp/probe.png
    local m; m=$(region_mean /tmp/probe.png 0.08 0.20)
    echo "   -> top region brightness $m"
    if [ "$m" -gt 150 ]; then echo "   -> player page is open"; return 0; fi
  done
  return 1
}

count_downloaded() {
  adb shell ls /data/data/$PKG/app_flutter/ 2>/dev/null | tr -d '\r' | grep -c '^a_' || true
}

adb wait-for-device
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true
adb shell cmd connectivity airplane-mode disable || true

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

echo "== step 2: stream an ayah (network on), staying on the list"
tap_until_change playing 1300 1250 1350 1200 1400 || fail "could not start an ayah from the list"
sleep 6
shot 03-playing
BOTTOM=$(region_mean "$SHOTS/03-playing.png" 0.90 0.98)
echo "   bottom region brightness with playback running: $BOTTOM"
if [ "$BOTTOM" -gt 110 ]; then fail "no docked player visible at the bottom of the list"; fi
echo "   -> docked player is present"
if [ "$(count_downloaded)" -ne 0 ]; then fail "files are on disk before any download, streaming cannot be proven"; fi
echo "   no downloaded files on disk yet, so anything that plays now is streamed"
STREAMED=0
read -r ST1 P1 <<< "$(ms_info)"
for i in 1 2 3; do
  sleep 5
  read -r ST2 P2 <<< "$(ms_info)"
  echo "   sample $i: state=$ST2 position $P1 -> $P2 ms"
  if [ "$ST2" = "3" ] && { [ "$P2" -gt "$P1" ] || [ "$P2" -lt 1500 ]; }; then STREAMED=1; fi
  ST1=$ST2; P1=$P2
done
if [ "$STREAMED" != "1" ]; then fail "streaming playback never advanced"; fi
echo "   -> streaming works: the ayah plays from the network with nothing saved"

echo "== step 3: open the full player from the docked player"
tap_until_player 1340 1300 1380 1260 1420 || fail "tapping the docked player did not open the player page"
shot 04-player

echo "== step 4: pause from the player"
tap_until_change pause 1530 1580 1480 || echo "   (pause tap did not change the screen)"
sleep 2
shot 05-player-paused

echo "== step 5: back to the list and download this section"
adb shell input keyevent 4
sleep 4
BEFORE=$(count_downloaded)
echo "   downloaded files before: $BEFORE"
STARTED=0
for y in 840 800 880 760 900 720; do
  echo "   tapping (download button) at 120,$y"
  adb shell input tap 120 "$y"
  sleep 6
  if [ "$(count_downloaded)" -gt 0 ]; then STARTED=1; break; fi
done
if [ "$STARTED" != "1" ]; then fail "could not find the download button"; fi
shot 06-downloading
for i in $(seq 1 24); do
  N=$(count_downloaded)
  echo "   downloaded files: $N"
  if [ "$N" -gt 0 ] && [ "$N" -eq "$(sleep 12; count_downloaded)" ]; then break; fi
  sleep 5
done
AFTER=$(count_downloaded)
echo "   downloaded files after: $AFTER"
shot 07-downloaded
if [ "$AFTER" -le 0 ]; then fail "the download button saved nothing to the device"; fi

echo "== step 6: play a downloaded ayah with the network off"
adb shell cmd connectivity airplane-mode enable || true
sleep 4
adb shell am force-stop "$PKG"
sleep 2
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null || fail "relaunch failed"
sleep 12
tap_until_change section 700 760 820 || fail "could not open a section offline"
tap_until_change offline-play 1300 1250 1350 1200 1400 || fail "could not start a downloaded ayah offline"
sleep 6
shot 08-offline
OFFLINE=0
read -r OS1 OP1 <<< "$(ms_info)"
for i in 1 2 3; do
  sleep 6
  read -r OS2 OP2 <<< "$(ms_info)"
  echo "   offline sample $i: state=$OS2 position $OP1 -> $OP2 ms"
  if [ "$OS2" = "3" ] && { [ "$OP2" -gt "$OP1" ] || [ "$OP2" -lt 1500 ]; }; then OFFLINE=1; fi
  OS1=$OS2; OP1=$OP2
done
if [ "$OFFLINE" != "1" ]; then fail "downloaded ayah did not play with the network off"; fi
echo "   -> offline playback works from the downloaded file"
adb shell cmd connectivity airplane-mode disable || true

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
print("OK: all screens distinct and non-blank")
PY

echo "== app log tail"
adb logcat -d | grep -iE "flutter|ayah|ExoPlayer" | tail -20 || true
echo "EMULATOR TEST PASSED"
