#!/usr/bin/env bash
#
# The daily check for the bundled herdr assets: rebuild them, then prove the
# 32-bit one is still loadable. Both halves are cheap enough to run unattended
# and the second is the only automated exercise the armeabi-v7a asset gets.
#
#   scripts/daily-check.sh
#
# To run it every morning:
#
#   17 3 * * * cd /path/to/termux-app && ANDROID_NDK_HOME=... \
#       scripts/daily-check.sh >> build/daily-check.log 2>&1
#
# The build half is build-herdr-termux.sh, which also enforces the per-ABI
# reproducibility ledger. The smoke half runs bionic's linker over the staged
# armeabi-v7a asset; it cannot reach main() on this host, so it asserts what can
# be asserted: the loader accepted the ELF and resolved the bionic libraries.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

echo "==> daily check: rebuilding the herdr assets"
./build-herdr-termux.sh || fail "build-herdr-termux.sh failed"

echo "==> daily check: armv7 loader smoke test"
./run-herdr-android32.sh --smoke || fail "the armv7 asset no longer loads"

echo "==> daily check: OK"
