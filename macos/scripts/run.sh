#!/bin/bash
# Launch Apple Music with the TransMusic lyric-translation hook injected.
# Requires SIP disabled + amfi_get_out_of_my_way=1 (already set on this Mac).
set -e
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DYLIB="$ROOT/build/transmusic.dylib"
MUSIC="/System/Applications/Music.app/Contents/MacOS/Music"

if [ ! -f "$DYLIB" ]; then
  echo "dylib missing, building…"; ( cd "$ROOT" && make ); fi

# 1) make sure the sidecar is up
if ! curl -s -m 2 http://127.0.0.1:58471/health >/dev/null 2>&1; then
  echo "starting sidecar…"
  ( "$ROOT/scripts/sidecar.sh" >/dev/null 2>&1 & )
  for i in 1 2 3 4 5; do
    sleep 1
    curl -s -m 2 http://127.0.0.1:58471/health >/dev/null 2>&1 && break
  done
fi

# 2) relaunch Music with the hook
osascript -e 'tell application "Music" to quit' >/dev/null 2>&1 || true
sleep 2
echo "launching Music with TransMusic…"
DYLD_INSERT_LIBRARIES="$DYLIB" "$MUSIC" >/tmp/transmusic_music.log 2>&1 &
echo "done. logs: /tmp/transmusic_music.log  +  ~/Library/Application Support/TransMusic/transmusicd.log"
