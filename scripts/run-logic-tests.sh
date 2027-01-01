#!/usr/bin/env bash
# Compiles the pure install logic with its standalone tests and runs them.
# Works on macOS (CI / local) with the system Swift compiler; no Xcode project,
# simulator, or BoringSSL build required.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/havalconnect-logic-tests"
swiftc -O \
  "$ROOT/ADBClient/Features/Install/InstallCore.swift" \
  "$ROOT/ADBClient/Features/Install/GitHubResolver.swift" \
  "$ROOT/ADBClient/Features/Toolbox/RemoteInputCore.swift" \
  "$ROOT/ADBClient/Features/Apps/APKMetadata.swift" \
  "$ROOT/Tests/LogicTests/main.swift" \
  -o "$OUT"
"$OUT"
