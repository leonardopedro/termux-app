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
# Arm32 guests only ever ran on the long-removed classic engine, so I also tried
# emulator 26.1.4 (build 4266726, the last with `-engine classic`, and it does
# ship emulator64-arm). Getting it to start needs three things beyond the host
# libraries (X11, pulse, NSS, libdrm, libGL, zlib under box64):
#
#   1. a registered `emulator` package. The repositories offer none, so write
#      emulator/package.xml by hand, reusing the ns5:genericDetailsType schema
#      of the cmdline-tools package; sdkmanager then lists it.
#   2. a platform-tools/ directory in the SDK root. The classic engine validates
#      the root with it and otherwise aborts with
#      "PANIC: Broken AVD system path. Check your ANDROID_SDK_ROOT value [...]"
#      even when image.sysdir.1 is correct. With both, avdmanager creates the AVD.
#   3. `-engine classic` plus `-qemu -append ... ipv6.disable=1 nosmp`: without
#      them the goldfish 3.4 kernel panics in inet6_init on this TCG.
#
# With all of that the guest really boots arm32 Android: init parses its rc
# files, starts ueventd, netd, ril-daemon, bootanim, healthd, and the emulator
# is briefly visible to adb as emulator-5554 on port 5555. It is not yet usable:
# the goldfish kernel panics nondeterministically under nested TCG (seen in
# addrconf_init, do_fork and vm_munmap, with 512M and 2G RAM alike, and in the
# kernel's own ldrex/strex sequences with `-cpu cortex-a9`), which kills adb
# before herdr can be pushed and run. Varying the CPU and single-stepping TCG do
# not help: single-step is too slow to finish a boot.
#
# TO ACTUALLY RUN the armeabi-v7a asset, use ./run-herdr-armv7-vm.sh: it boots a
# mainline armv7 kernel in an initramfs under qemu-system-arm and executes the
# asset there (bionic needs a kernel, not Android), asserting the version it
# prints. This script remains as the Android-image route and its smoke check.
#
# Usage: ./run-herdr-android32.sh [--rebuild-env] [--smoke] [-- extra herdr args]
#
#   --smoke  Assert that bionic's linker accepts the asset and loads its
#            dependencies, without expecting herdr to reach main.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENV_DIR="$SCRIPT_DIR/build/android32-sdk"
ROOT_DIR="$ENV_DIR/root32"
IMAGE="system-images;android-24;default;armeabi-v7a"
ASSET="$SCRIPT_DIR/app/src/main/assets/herdr/armeabi-v7a/herdr"
TIMEOUT="${ANDROID32_TIMEOUT:-60}"

REBUILD=0
SMOKE=0
if [ "${1:-}" = "--rebuild-env" ]; then
    REBUILD=1
    shift
fi
if [ "${1:-}" = "--smoke" ]; then
    SMOKE=1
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

if [ "$SMOKE" -eq 1 ]; then
    # A smoke test cannot ask the binary to print anything: bionic never reaches
    # main here. What it can prove is that qemu's loader accepted the ELF and the
    # guest linker resolved and mapped the bionic libraries the asset needs.
    echo "==> Smoke-testing $ASSET under qemu-arm (timeout ${TIMEOUT}s)"
    TRACE="$(mktemp)"
    set +e
    LD_PRELOAD="$ENV_DIR/libfakepers.so" timeout "$TIMEOUT" "$QEMU_BIN" \
        -U LD_PRELOAD -L "$ROOT_DIR" -strace "$ASSET" "$@" > /dev/null 2> "$TRACE"
    set -e
    if grep -qE "Exec format error|has unexpected e_type|CANNOT LINK EXECUTABLE" "$TRACE"; then
        echo "FAIL: the loader rejected the asset" >&2
        grep -m3 -E "Exec format error|has unexpected e_type|CANNOT LINK EXECUTABLE" "$TRACE" >&2
        exit 1
    fi
    if ! grep -q '/system/lib/libc.so' "$TRACE"; then
        echo "FAIL: the guest linker never opened libc, so the image's bionic" >&2
        echo "      libraries were not resolved" >&2
        exit 1
    fi
    if ! grep -qE '^(\[pid [0-9]+\] )?[0-9]+ mmap2?\(' "$TRACE"; then
        echo "FAIL: no segment mappings recorded" >&2
        exit 1
    fi
    echo "PASS: bionic loaded the asset and mapped $(grep -c ' mmap' "$TRACE") segments"
    echo "      opened: $(grep -oE '/system/lib/lib[a-z0-9+._-]+\.so' "$TRACE" | sort -u | tr '\n' ' ')"
    exit 0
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
