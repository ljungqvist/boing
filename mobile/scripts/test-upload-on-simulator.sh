#!/bin/bash
# Tests the recording uploads (modules/boing-upload, iOS) of the Boing app installed on a booted iOS
# simulator, against a local stub server (scripts/upload-stub.py; the simulator shares this Mac's
# localhost), never the real one. The app's settings.json is replaced: consent given, and
# `uploadServer: http://localhost:<port>` (a setting, not a launch argument: iOS starts the app again in
# the background without its launch arguments). Kept jumps are staged in its Documents/debug the way
# the app keeps them (clip, session.json, `.ready`). Checks:
#   1. every file of every ready folder arrives, folders in name order, clips first and session.json
#      last, then /done; a folder without `.ready` is not sent;
#   2. a folder is deleted only after /done;
#   3. with the server down the folder stays, and is sent once the server is back (the retry wait);
#   4. a clip that finishes with the app closed: iOS starts the app in the background, which sends
#      session.json and /done and deletes the folder;
#   5. an upload carries on with the app closed, and stop() (the app started without consent)
#      cancels it;
# and that the simulator's log shows no request to the real server.
#
#   scripts/test-upload-on-simulator.sh <clip.mp4>
# KEY: the upload key the app was built with (EXPO_PUBLIC_BOING_UPLOAD_KEY), none by default.
set -euo pipefail
CLIP=$1
SIM=${SIM:-booted}
PORT=${PORT:-8766}
KEY=${KEY:-}
APP=info.ljungqvist.boing
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(mktemp -d -t boing-upload)
PHONE=0123456789ab
VERSION=$(sed -nE 's/^export const CONSENT_VERSION = ([0-9]+);.*/\1/p' "$HERE/../src/logic/consent.ts")
DOCS="$(xcrun simctl get_app_container "$SIM" "$APP" data)/Documents"
DEBUG="$DOCS/debug"
LOG=$OUT/log.txt
STUB=

stub() { # [stub options]: (re)starts the stub server
  stop_stub
  python3 "$HERE/upload-stub.py" "$OUT" --port "$PORT" --key "$KEY" --folders "$DEBUG" "$@" &
  STUB=$!
  sleep 1
}
stop_stub() { [[ -z $STUB ]] || { kill "$STUB" 2>/dev/null || true; wait "$STUB" 2>/dev/null || true; STUB=; }; }
trap 'stop_stub; xcrun simctl terminate "$SIM" "$APP" > /dev/null 2>&1 || true' EXIT
fail() {
  echo "FAIL: $*" >&2
  echo "stub log:" >&2; cat "$LOG" >&2 2>/dev/null || echo "(empty)" >&2
  echo "Documents/debug:" >&2; ls -laR "$DEBUG" >&2 2>/dev/null || true
  exit 1
}
launch() { # keep: true (uploads on) or false (consent withdrawn: the app calls stop())
  local consent=null
  [[ $1 == true ]] && consent='{"version":'$VERSION',"at":"2026-01-01T00:00:00.000Z"}'
  xcrun simctl terminate "$SIM" "$APP" > /dev/null 2>&1 || true
  printf '{"phoneId":"%s","keep":%s,"consent":%s,"consentAsked":%s,"uploadServer":"http://localhost:%s"}' \
    "$PHONE" "$1" "$consent" "$VERSION" "$PORT" > "$DOCS/settings.json"
  python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$DOCS/settings.json" || fail "bad settings.json"
  xcrun simctl launch "$SIM" "$APP" > /dev/null
}
stage() { # folder, files…: a kept jump (the clip under each name, then session.json and .ready)
  local d=$DEBUG/$1; shift
  mkdir -p "$d"
  for f in "$@"; do cp "$CLIP" "$d/$f"; done
  echo '{"test":true}' > "$d/session.json"
  touch "$d/.ready"
}
wait_for() { # pattern, seconds
  local start=$SECONDS
  until grep -qE "$1" "$LOG" 2>/dev/null; do
    (( SECONDS - start < $2 )) || fail "no '$1' within $2 s"
    sleep 1
  done
}
wait_gone() { # folder, seconds
  local start=$SECONDS
  while [[ -d $DEBUG/$1 ]]; do
    (( SECONDS - start < $2 )) || fail "$1 is still on the phone after $2 s"
    sleep 1
  done
}

real_requests() { # requests to the real server since the test started (the simulator's log)
  xcrun simctl spawn "$SIM" log show --start "$START" --style compact \
    --predicate 'process != "log" AND eventMessage CONTAINS "ljungqvist.info/boing"' 2>/dev/null \
    | grep "ljungqvist.info/boing" || true
}
START=$(date "+%Y-%m-%d %H:%M:%S")
xcrun simctl terminate "$SIM" "$APP" > /dev/null 2>&1 || true
rm -rf "$DEBUG"
mkdir -p "$DEBUG"
A=2026-01-01_000001; B=2026-01-01_000002; N=2026-01-01_000000; C=2026-01-01_000003; D=2026-01-01_000004
E=2026-01-01_000005

echo "1, 2. Uploads in order, folders deleted after /done"
stage "$B" b.mp4 a.mp4
stage "$A" clip.mp4
mkdir -p "$DEBUG/$N" && cp "$CLIP" "$DEBUG/$N/clip.mp4" # not ready: stays
stub
launch true
wait_for "^DONE ${B}_$PHONE" 120
wait_gone "$A" 10
wait_gone "$B" 10
SIZE=$(wc -c < "$CLIP" | tr -d ' ')
JSON=$(echo '{"test":true}' | wc -c | tr -d ' ')
EXPECT="PUT ${A}_$PHONE clip.mp4 $SIZE folder-present
PUT ${A}_$PHONE session.json $JSON folder-present
DONE ${A}_$PHONE folder-present
PUT ${B}_$PHONE a.mp4 $SIZE folder-present
PUT ${B}_$PHONE b.mp4 $SIZE folder-present
PUT ${B}_$PHONE session.json $JSON folder-present
DONE ${B}_$PHONE folder-present"
GOT=$(grep -vE "^BEGIN" "$LOG")
[[ $GOT == "$EXPECT" ]] || fail "requests differ from the expected ones:
$EXPECT"
for f in "${A}_$PHONE/clip.mp4" "${B}_$PHONE/a.mp4" "${B}_$PHONE/b.mp4"; do cmp -s "$CLIP" "$OUT/$f" || fail "$f differs from the clip"; done
[[ -f $DEBUG/$N/clip.mp4 ]] || fail "the folder without .ready was deleted"
grep -q "$N" "$LOG" && fail "the folder without .ready was sent"
rm -rf "${DEBUG:?}/$N"
echo "   ok: $(grep -c . "$LOG") log lines, both folders deleted after their /done"

echo "3. Server down: the folder stays, and is sent once it is back"
stop_stub
: > "$LOG"
stage "$C" clip.mp4
T0=$SECONDS
launch true
sleep 8 # the first try and the retry after 5 s fail
[[ -d $DEBUG/$C ]] || fail "$C was deleted while the server was down"
[[ ! -s $LOG ]] || fail "requests arrived while the server was down"
stub
# The next retry: 15 s after the start, but iOS may start a waiting request later than asked.
wait_for "^DONE ${C}_$PHONE folder-present" 120
wait_gone "$C" 10
echo "   ok: sent $(( SECONDS - T0 )) s after the app started, the server back after 9 s"

echo "4. A clip finishes with the app closed: the app, started in the background, finishes the jump"
: > "$LOG"
head -c 6000000 /dev/urandom > "$OUT/clip6.mp4"
mkdir -p "$DEBUG/$E" && cp "$OUT/clip6.mp4" "$DEBUG/$E/clip.mp4" && echo '{"test":true}' > "$DEBUG/$E/session.json" && touch "$DEBUG/$E/.ready"
stub --slow 400000 # 15 s for the clip
launch true
wait_for "^BEGIN ${E}_$PHONE clip.mp4" 60
sleep 2
xcrun simctl terminate "$SIM" "$APP"
T0=$SECONDS
wait_for "^DONE ${E}_$PHONE folder-present" 120
wait_gone "$E" 10
GOT=$(grep -vE "^BEGIN" "$LOG" | cut -d' ' -f1-3)
[[ $GOT == "PUT ${E}_$PHONE clip.mp4
PUT ${E}_$PHONE session.json
DONE ${E}_$PHONE folder-present" ]] || fail "unexpected requests"
cmp -s "$OUT/clip6.mp4" "$OUT/${E}_$PHONE/clip.mp4" || fail "the clip differs"
echo "   ok: finished $(( SECONDS - T0 )) s after the app was closed"

echo "5. Uploads carry on with the app closed; stop() cancels them"
: > "$LOG"
head -c 20000000 /dev/urandom > "$OUT/big.mp4"
mkdir -p "$DEBUG/$D" && cp "$OUT/big.mp4" "$DEBUG/$D/clip.mp4" && echo '{"test":true}' > "$DEBUG/$D/session.json" && touch "$DEBUG/$D/.ready"
stub --slow 200000 # 100 s for the clip
launch true
wait_for "^BEGIN ${D}_$PHONE clip.mp4" 60
sleep 3
xcrun simctl terminate "$SIM" "$APP"
sleep 8
grep -qE "^ABORT" "$LOG" && fail "closing the app stopped the upload"
echo "   ok: still uploading 8 s after the app was closed"
launch false
wait_for "^ABORT ${D}_$PHONE clip.mp4" 30
sleep 10
grep -qE "^(PUT|DONE) ${D}" "$LOG" && fail "sent after stop()"
[[ -d $DEBUG/$D ]] || fail "$D was deleted"
echo "   ok: stop() cancelled the upload; nothing sent afterwards"
rm -rf "${DEBUG:?}/$D"

echo "No request to the real server"
REAL=$(real_requests)
[[ -z $REAL ]] || fail "requests went to the real server:
$REAL"
echo "PASS"
