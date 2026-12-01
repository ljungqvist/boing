#!/bin/bash
# Analyse a video file with the Boing app installed on a booted iOS simulator, and print the app's
# result (JSON). The video is copied into the app's Documents folder (a folder on this Mac); the app
# is (re)started with the launch argument `-boingAnalyze <path>` (a boing:// link would wait for an
# "Open in Boing?" prompt) and writes the result to its Documents/boing-file-result.json (iOS
# release builds don't log). The pose models download on first use.
# (Until 2026-12 the video was served over HTTP from this Mac; on CI runners every download after
# the first took 10–35 s, and one timed out.)
#
#   scripts/analyze-on-simulator.sh <video.mp4> [timeout seconds]
set -euo pipefail
VIDEO=$1
TIMEOUT=${2:-900}
SIM=${SIM:-booted}
APP=info.ljungqvist.boing

DOCS="$(xcrun simctl get_app_container "$SIM" "$APP" data)/Documents"
mkdir -p "$DOCS"
RESULT="$DOCS/boing-file-result.json"
LOG="$DOCS/boing-test-log.txt" # the app's status lines while testing
COPY="$DOCS/boing-test-$(basename "$VIDEO")"
trap 'rm -f "$COPY"' EXIT
rm -f "$RESULT" "$LOG"
cp "$VIDEO" "$COPY"
xcrun simctl terminate "$SIM" "$APP" > /dev/null 2>&1 || true
xcrun simctl launch "$SIM" "$APP" -boingAnalyze "$COPY" > /dev/null
sleep 15
if [[ ! -s $LOG ]]; then
  echo "the app didn't start the analysis; screen text:" >&2
  SHOT=$(mktemp -t boing).png
  xcrun simctl io "$SIM" screenshot "$SHOT" > /dev/null 2>&1
  swift "$(dirname "$0")/ocr.swift" "$SHOT" >&2 || true
  exit 1
fi

start=$(date +%s)
until [[ -s $RESULT ]]; do
  if (( $(date +%s) - start > TIMEOUT )); then
    echo "timeout after $TIMEOUT s; app status lines:" >&2
    cat "$LOG" >&2 2>/dev/null || echo "(none: the launch argument never reached the app)" >&2
    xcrun simctl spawn "$SIM" launchctl list 2>/dev/null | grep -i "$APP" >&2 || echo "(the app is not running)" >&2
    exit 1
  fi
  sleep 3
done
cat "$LOG" >&2 2>/dev/null || true
cat "$RESULT"
echo
