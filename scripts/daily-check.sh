#!/usr/bin/env bash
#
# The daily check for the bundled herdr assets: rebuild them, then prove the
# 32-bit one still loads and still runs. All three halves are cheap enough to
# run unattended.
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
# armeabi-v7a asset under qemu-user, where it cannot reach main(): it asserts
# that the loader accepted the ELF and resolved the bionic libraries. The VM
# half boots a real armv7 Linux kernel and asserts that the asset reaches main
# and prints its version.
#
# Both 32-bit halves need the API 24 armeabi-v7a image, which
# ./run-herdr-android32.sh provisions on first use (~200MB download).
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

echo "==> daily check: armv7 asset execution"
./run-herdr-armv7-vm.sh || fail "the armv7 asset no longer runs"

echo "==> daily check: OK"
