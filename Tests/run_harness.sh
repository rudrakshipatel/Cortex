#!/bin/sh
# Compile + run the standalone logic harness (no Xcode test target needed).
# Usage: Tests/run_harness.sh
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/curion_logic_harness"
xcrun swiftc -swift-version 5 "$ROOT"/Shared/Logic/*.swift "$ROOT"/CortexAdmin/Admin/CreditAnalyticsModel.swift "$ROOT"/Tests/Harness/*.swift -o "$OUT"
"$OUT"
