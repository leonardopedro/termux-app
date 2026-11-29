#!/usr/bin/env bash
#
# Provisions a 32-bit Android environment and runs the staged armeabi-v7a herdr
# asset in it, so the 32-bit asset can be exercised without a 32-bit device.
#
# The environment is the API 24 armeabi-v7a system image (the oldest image that
# provides the preadv64/openpty herdr's bionic build needs), extracted to
# build/android32-sdk/root32, run through qemu-arm in user mode.
#
# KNOWN LIMITATION: Android's libc aborts at startup unless the process can set
# the PER_LINUX32 personality, and again deadlocks later in its allocator init
# under qemu-user when the host kernel has no 32-bit ARM support
# (CONFIG_COMPAT=n). build/android32-sdk/libfakepers.so hides the first, but the
# deadlock means herdr is loaded (the linker prints its DT_FLAGS_1 warning) and
# never reaches main. On a host whose kernel supports 32-bit ARM, either run the
# binary directly or expect qemu to be unnecessary.
#
# GOOGLE'S EMULATOR IS NOT AN ALTERNATIVE: the SDK repositories this script can
# reach do not offer an `emulator` package at all (sdkmanager answers "Failed to
# find package 'emulator'" for both cmdline-tools 22.0 and 19.0), and the current
# emulator fetched by hand from repository2-3.xml (37.4.2, linux_x64) refuses
# this guest outright:
#
#     FATAL | CPU Architecture 'arm' is not supported by the QEMU2 emulator
#
# Arm32 guests only ever ran on the long-removed classic engine. Running the
# emulator here would also need a host stack of X11, pulse, NSS, libdrm and
# friends under box64, and would then be qemu-in-box64 nesting. A real 32-bit
# device is the only practical way to execute the armeabi-v7a asset; the one
# device this work had access to reports `ro.product.cpu.abilist32` as empty.
#
# Usage: ./run-herdr-android32.sh [--rebuild-env] [-- extra herdr args]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENV_DIR="$SCRIPT_DIR/build/android32-sdk"
ROOT_DIR="$ENV_DIR/root32"
IMAGE="system-images;android-24;default;armeabi-v7a"
ASSET="$SCRIPT_DIR/app/src/main/assets/herdr/armeabi-v7a/herdr"
TIMEOUT="${ANDROID32_TIMEOUT:-60}"

REBUILD=0
if [ "${1:-}" = "--rebuild-env" ]; then
    REBUILD=1
    shift
fi
[ "${1:-}" = "--" ] && shift

[ -x "$ASSET" ] || {
    echo "error: no staged armeabi-v7a asset at $ASSET" >&2
    echo "       run ./build-herdr-termux.sh first" >&2
    exit 1
}
command -v nix >/dev/null || {
    echo "error: nix is required for qemu, 7z and the personality shim" >&2
    exit 1
}

find_sdkmanager() {
    local sdk
    for sdk in "${ANDROID_HOME:-}" "$SCRIPT_DIR/.local-sdk" \
        "${ANDROID_NDK_HOME%/ndk/*}" "$(dirname "${ANDROID_NDK_HOME:-/nonexistent}")"; do
        [ -n "$sdk" ] || continue
        for candidate in "$sdk"/cmdline-tools/*/bin/sdkmanager; do
            [ -x "$candidate" ] && { printf '%s\n' "$candidate"; return 0; }
        done
    done
    return 1
}

echo "==> Resolving qemu-arm"
QEMU_BIN="$(nix build --no-link --print-out-paths nixpkgs#qemu)/bin/qemu-arm"

if [ ! -f "$ENV_DIR/libfakepers.so" ]; then
    echo "==> Building the personality shim"
    nix-shell -p gcc --run "gcc -shared -fPIC -O2 -o '$ENV_DIR/libfakepers.so' '$SCRIPT_DIR/scripts/fakepers.c'"
fi

if [ "$REBUILD" -eq 1 ] || [ ! -d "$ROOT_DIR/system" ]; then
    echo "==> Resolving build tools"
    SEVEN_ZIP=""
    while read -r out; do
        [ -x "$out/bin/7z" ] && SEVEN_ZIP="$out/bin/7z"
    done < <(nix build --no-link --print-out-paths nixpkgs#p7zip)
    [ -n "$SEVEN_ZIP" ] || { echo "error: no 7z from nixpkgs#p7zip" >&2; exit 1; }

    SDKMANAGER="$(find_sdkmanager)" || {
        echo "error: no cmdline-tools sdkmanager (set ANDROID_HOME)" >&2
        exit 1
    }

    mkdir -p "$ENV_DIR"
    echo "==> Fetching $IMAGE"
    # sdkmanager prompts for the package licence on a fresh sdk_root; `yes`
    # always dies of SIGPIPE once the prompt is answered, so look at its status
    # rather than letting pipefail turn that into a failure.
    set +o pipefail
    yes | "$SDKMANAGER" --sdk_root="$ENV_DIR" "$IMAGE" >/dev/null
    SDKMANAGER_STATUS=${PIPESTATUS[1]}
    set -o pipefail
    [ "$SDKMANAGER_STATUS" -eq 0 ] || {
        echo "error: sdkmanager failed to install $IMAGE (status $SDKMANAGER_STATUS)" >&2
        exit 1
    }

    echo "==> Extracting the system image"
    rm -rf "$ROOT_DIR"
    mkdir -p "$ROOT_DIR"
    # system.img is the /system partition, so the image root is the archive root;
    # the symlink lets the absolute /system/... paths bionic uses resolve.
    "$SEVEN_ZIP" x -y -o"$ROOT_DIR" "$ENV_DIR/system-images/android-24/default/armeabi-v7a/system.img" >/dev/null
    ln -sfn . "$ROOT_DIR/system"
fi

echo "==> Running $ASSET under qemu-arm (timeout ${TIMEOUT}s)"
set +e
LD_PRELOAD="$ENV_DIR/libfakepers.so" timeout "$TIMEOUT" "$QEMU_BIN" -U LD_PRELOAD \
    -L "$ROOT_DIR" "$ASSET" "$@"
STATUS=$?
set -e

case "$STATUS" in
    0) echo "==> herdr exited cleanly" ;;
    124) echo "==> timed out: bionic started but did not reach main" \
             "(see the known limitation above)" >&2 ;;
    *) echo "==> herdr exited with status $STATUS" >&2 ;;
esac
exit "$STATUS"
