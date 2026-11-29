#!/usr/bin/env bash
#
# The daily check for the bundled herdr assets: rebuild them, then prove the
# 32-bit one still loads and all three still do real work. Every phase is cheap
# enough to run unattended.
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
# phases boot a real Linux kernel per ABI and assert that each asset reaches
# main and does real work (version, default config, config load, completion).
#
# The armv7 phases need the API 24 armeabi-v7a image, which
# ./run-herdr-android32.sh provisions on first use (~200MB download); the
# arm64-v8a and x86_64 VM phases install their own image (~300MB each).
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
./run-herdr-vm.sh --abi armeabi-v7a || fail "the armv7 asset no longer runs"

echo "==> daily check: arm64 asset execution"
./run-herdr-vm.sh --abi arm64-v8a || fail "the arm64 asset no longer runs"

echo "==> daily check: x86_64 asset execution"
./run-herdr-vm.sh --abi x86_64 || fail "the x86_64 asset no longer runs"

echo "==> daily check: OK"
