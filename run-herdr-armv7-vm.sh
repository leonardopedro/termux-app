#!/usr/bin/env bash
#
# Runs the staged armeabi-v7a herdr asset on a real 32-bit ARM Linux kernel and
# checks that it does real work (version, default config, config load, shell
# completion).
#
# This is a thin wrapper: ./run-herdr-vm.sh carries the initramfs, the kernel
# boot and the assertions, and also runs the x86_64 asset the same way. Kept
# under the old name because the README and ./scripts/daily-check.sh cite it.
#
# Usage: ./run-herdr-armv7-vm.sh [--rebuild-root]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$SCRIPT_DIR/run-herdr-vm.sh" --abi armeabi-v7a "$@"
