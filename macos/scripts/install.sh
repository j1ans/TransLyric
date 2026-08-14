#!/bin/bash
# Install TransMusic: build the dylib and register the sidecar LaunchAgent.
set -e
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "[1/3] building dylib…"
( cd "$ROOT" && make )

echo "[2/3] installing sidecar LaunchAgent…"
AGENTS="$HOME/Library/LaunchAgents"
mkdir -p "$AGENTS"
PLIST="$AGENTS/com.transmusic.sidecar.plist"
sed "s#__ROOT__#$ROOT#g" "$ROOT/scripts/com.transmusic.sidecar.plist" > "$PLIST"
launchctl unload "$PLIST" >/dev/null 2>&1 || true
launchctl load "$PLIST"
sleep 1
if curl -s -m 3 http://127.0.0.1:58471/health >/dev/null 2>&1; then
  echo "      sidecar is up."
else
  echo "      WARNING: sidecar did not respond yet (check /tmp/transmusic_sidecar.err)."
fi

echo "[3/3] done."
echo
echo "To use:  $ROOT/scripts/run.sh      (relaunches Music with the hook)"
echo "The sidecar now starts automatically at login."
