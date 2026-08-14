#!/bin/bash
# Start the TransMusic sidecar daemon (foreground; used by LaunchAgent too).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec /usr/bin/python3 "$ROOT/sidecar/transmusicd.py"
