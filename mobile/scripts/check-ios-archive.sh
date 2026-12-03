#!/usr/bin/env bash
# Checks an .xcarchive before it is exported: bundle id, CFBundleShortVersionString (app.json's version),
# CFBundleVersion (the build number), and that the JS bundle carries the EXPO_PUBLIC_ values: the commit
# (EXPO_PUBLIC_BOING_COMMIT, else the build number) and, when EXPO_PUBLIC_BOING_UPLOAD_KEY is set, the upload
# key (never printed).
# Used by .github/workflows/ios-testflight.yml; works on any Mac.
# Usage: check-ios-archive.sh <Boing.xcarchive> <build-number> <version> [bundle-id]
set -euo pipefail

if [[ $# -lt 3 || $# -gt 4 ]]; then
  echo "Usage: $0 <Boing.xcarchive> <build-number> <version> [bundle-id]" >&2
  exit 1
fi
archive=$1 build=$2 version=$3 bundle_id=${4:-info.ljungqvist.boing}
plist="$archive/Products/Applications/Boing.app/Info.plist"
if [[ ! -f $plist ]]; then
  echo "::error::No app in the archive: $plist is missing." >&2
  exit 1
fi

read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
status=0
for pair in "CFBundleIdentifier=$bundle_id" "CFBundleShortVersionString=$version" "CFBundleVersion=$build"; do
  key=${pair%%=*} want=${pair#*=}
  got=$(read_key "$key" 2>/dev/null) || got="<missing>"
  if [[ $got == "$want" ]]; then
    echo "$key = $got"
  else
    echo "::error::$key is '$got', expected '$want'." >&2
    status=1
  fi
done

bundle="$archive/Products/Applications/Boing.app/main.jsbundle"
if [[ ! -f $bundle ]]; then
  echo "::error::No JS bundle in the archive: $bundle is missing." >&2
  status=1
else
  # The commit (7 hex digits) is a better marker than a short build number, which can occur anywhere.
  if [[ -n ${EXPO_PUBLIC_BOING_COMMIT:-} ]]; then
    marker="commit $EXPO_PUBLIC_BOING_COMMIT" needle=$EXPO_PUBLIC_BOING_COMMIT
  else
    marker="build number $build" needle=$build
  fi
  if LC_ALL=C grep -aqF -- "$needle" "$bundle"; then
    echo "JS bundle: has $marker"
  else
    echo "::error::The JS bundle lacks $marker: EXPO_PUBLIC_ values did not reach it (stale Metro transform cache? See cacheVersion in metro.config.js)." >&2
    status=1
  fi
  if [[ -n ${EXPO_PUBLIC_BOING_UPLOAD_KEY:-} ]]; then
    if LC_ALL=C grep -aqF -- "$EXPO_PUBLIC_BOING_UPLOAD_KEY" "$bundle"; then
      echo "JS bundle: has the upload key"
    else
      echo "::error::The JS bundle lacks the upload key: recordings would be refused (403)." >&2
      status=1
    fi
  fi
fi
exit $status
