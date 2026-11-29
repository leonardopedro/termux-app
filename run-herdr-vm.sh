#!/usr/bin/env bash
#
# Executes a staged herdr Android asset on a real Linux kernel of the same
# architecture (arm64-v8a, armeabi-v7a or x86_64), and checks that the binary
# does real work rather than only starting:
#
#   herdr --version          prints the version it was built from
#   herdr --default-config   renders the full default configuration
#   herdr config check       reads and validates a configuration file
#   herdr completion bash    builds the CLI and generates a completion script
#
# Why this works when the other routes do not: bionic needs a kernel, not
# Android. Neither a device nor Google's emulator is required, so this boots an
# Alpine kernel (vmlinuz-lts) and minirootfs in an initramfs under
# qemu-system-*, which runs armeabi-v7a natively here (no box64 in the way) and
# arm64-v8a and x86_64 under TCG on this aarch64 host. The minirootfs supplies busybox and
# musl for /init; /system/bin/linker* and /system/lib* come from the API 24
# system images, so the kernel resolves each asset's PT_INTERP exactly as an
# Android device would and the asset reaches main().
#
# The older alternatives stay documented in ./run-herdr-android32.sh: qemu-arm
# user mode deadlocks in bionic's allocator on this host, and the classic-engine
# emulator panics in the guest kernel (its ldrex/strex sequences) before adb can
# push anything. A real arm64 device never runs these assets either: it reports
# no 32-bit ABI, and it cannot run the x86_64 one at all.
#
# Downloads ~11MB from dl-cdn.alpinelinux.org per ABI on first use; kernel,
# minirootfs and the assembled initramfs are cached under build/herdr-<abi>-vm/.
# The 64-bit runs also need their API 24 system image (~300MB), which this
# script installs with sdkmanager on first use and extracts to root64/root64a.
#
# Usage: ./run-herdr-vm.sh [--abi arm64-v8a|armeabi-v7a|x86_64] [--rebuild-root]
#   --abi            which staged asset to run (default: armeabi-v7a)
#   --rebuild-root   re-extract the minirootfs and rebuild the initramfs
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENV_DIR="$SCRIPT_DIR/build/android32-sdk"
ALPINE_URL_BASE="https://dl-cdn.alpinelinux.org/alpine/v3.22/releases"
TIMEOUT="${HERDR_VM_TIMEOUT:-300}"

ABI="armeabi-v7a"
REBUILD=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --abi) ABI="${2:?--abi needs a value}"; shift 2 ;;
        --abi=*) ABI="${1#--abi=}"; shift ;;
        --rebuild-root) REBUILD=1; shift ;;
        *) echo "error: unknown argument $1" >&2; exit 2 ;;
    esac
done

case "$ABI" in
    armeabi-v7a)
        MACHINE_ARCH="armv7"
        UNAME_ARCH="armv7l"
        LINKER="linker"
        LIBDIR="lib"
        QEMU_BIN_NAME="qemu-system-arm"
        QEMU_ARGS=(-M virt -cpu cortex-a15)
        CONSOLE="ttyAMA0"
        ANDROID_ROOT="$ENV_DIR/root32"
        ANDROID_IMAGE="system-images;android-24;default;armeabi-v7a"
        PROVISION_HINT="./run-herdr-android32.sh --rebuild-env"
        ;;
    arm64-v8a)
        MACHINE_ARCH="aarch64"
        UNAME_ARCH="aarch64"
        LINKER="linker64"
        LIBDIR="lib64"
        QEMU_BIN_NAME="qemu-system-aarch64"
        QEMU_ARGS=(-M virt -cpu cortex-a57)
        CONSOLE="ttyAMA0"
        ANDROID_ROOT="$ENV_DIR/root64a"
        ANDROID_IMAGE="system-images;android-24;default;arm64-v8a"
        ANDROID_IMAGE_DIR="arm64-v8a"
        PROVISION_HINT="this script --abi arm64-v8a"
        ;;
    x86_64)
        MACHINE_ARCH="x86_64"
        UNAME_ARCH="x86_64"
        LINKER="linker64"
        LIBDIR="lib64"
        QEMU_BIN_NAME="qemu-system-x86_64"
        QEMU_ARGS=(-M pc -cpu max)
        CONSOLE="ttyS0"
        ANDROID_ROOT="$ENV_DIR/root64"
        ANDROID_IMAGE="system-images;android-24;default;x86_64"
        ANDROID_IMAGE_DIR="x86_64"
        PROVISION_HINT="this script --abi x86_64"
        ;;
    *)
        echo "error: unsupported ABI '$ABI' (expected arm64-v8a, armeabi-v7a or x86_64)" >&2
        exit 2
        ;;
esac

ASSET="$SCRIPT_DIR/app/src/main/assets/herdr/$ABI/herdr"
VERSION_FILE="$SCRIPT_DIR/app/src/main/assets/herdr/$ABI/version.txt"
VM_DIR="$SCRIPT_DIR/build/herdr-$ABI-vm"
ALPINE_URL="$ALPINE_URL_BASE/$MACHINE_ARCH"
KERNEL_URL="$ALPINE_URL/netboot/vmlinuz-lts"
MINIROOTFS="alpine-minirootfs-3.22.0-$MACHINE_ARCH.tar.gz"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

[ -x "$ASSET" ] || {
    echo "error: no staged $ABI asset at $ASSET" >&2
    echo "       run ./build-herdr-termux.sh first" >&2
    exit 1
}
[ -f "$VERSION_FILE" ] || fail "no $VERSION_FILE to compare against"
command -v nix >/dev/null || fail "nix is required for qemu, cpio and 7z"

# version.txt is "<crate version>+<hash>"; the binary prints "herdr <version>".
EXPECT_VERSION="$(tr -d '\n' < "$VERSION_FILE")"
EXPECT="herdr ${EXPECT_VERSION%%+*}"

resolve_nix_bin() {
    local package="$1" name="$2" out
    while read -r out; do
        [ -x "$out/bin/$name" ] && { printf '%s\n' "$out/bin/$name"; return 0; }
    done < <(nix build --no-link --print-out-paths "nixpkgs#$package")
    return 1
}

find_sdkmanager() {
    local sdk
    for sdk in "${ANDROID_HOME:-}" "$ENV_DIR" \
        "$(dirname "$(dirname "${ANDROID_NDK_HOME:-/nonexistent}")")"; do
        [ -n "$sdk" ] || continue
        for candidate in "$sdk"/cmdline-tools/*/bin/sdkmanager; do
            [ -x "$candidate" ] && { printf '%s\n' "$candidate"; return 0; }
        done
    done
    return 1
}

# The API 24 images are the oldest that provide the preadv64/openpty herdr's
# bionic build needs, and they are the only place the matching linker and
# libraries come from. armv7 is provisioned by ./run-herdr-android32.sh (the
# Android-image route); the 64-bit images have no other consumer, so they are
# installed here.
if [ ! -f "$ANDROID_ROOT/system/bin/$LINKER" ]; then
    [ "$ABI" != "armeabi-v7a" ] || {
        echo "error: no Android system image at $ANDROID_ROOT" >&2
        echo "       run $PROVISION_HINT first" >&2
        exit 1
    }
    SEVEN_ZIP="$(resolve_nix_bin p7zip 7z)" || fail "no 7z from nixpkgs#p7zip"
    SYSTEM_IMG="$ENV_DIR/system-images/android-24/default/$ANDROID_IMAGE_DIR/system.img"

    if [ ! -f "$SYSTEM_IMG" ]; then
        command -v java >/dev/null || {
            echo "error: sdkmanager needs java on PATH to install $ANDROID_IMAGE" >&2
            echo "       nix-shell -p jdk21_headless --run './run-herdr-vm.sh --abi $ABI'" >&2
            exit 1
        }
        SDKMANAGER="$(find_sdkmanager)" || fail "no cmdline-tools sdkmanager (set ANDROID_HOME)"

        echo "==> Fetching $ANDROID_IMAGE (~250MB)"
        # sdkmanager prompts for the package licence on a fresh sdk_root; `yes`
        # always dies of SIGPIPE once the prompt is answered, so look at its
        # status rather than letting pipefail turn that into a failure.
        set +o pipefail
        yes | "$SDKMANAGER" --sdk_root="$ENV_DIR" "$ANDROID_IMAGE" >/dev/null
        SDKMANAGER_STATUS=${PIPESTATUS[1]}
        set -o pipefail
        [ "$SDKMANAGER_STATUS" -eq 0 ] || fail "sdkmanager failed to install $ANDROID_IMAGE"
    fi

    echo "==> Extracting the $ABI system image"
    rm -rf "$ANDROID_ROOT"
    mkdir -p "$ANDROID_ROOT"
    # system.img is the /system partition, so the image root is the archive
    # root; the symlink lets the absolute /system/... paths bionic uses resolve.
    "$SEVEN_ZIP" x -y -o"$ANDROID_ROOT" "$SYSTEM_IMG" >/dev/null
    ln -sfn . "$ANDROID_ROOT/system"
fi

echo "==> Resolving $QEMU_BIN_NAME and cpio"
QEMU_BIN="$(resolve_nix_bin qemu "$QEMU_BIN_NAME")" || fail "no $QEMU_BIN_NAME from nixpkgs#qemu"
CPIO_BIN="$(resolve_nix_bin cpio cpio)" || fail "no cpio from nixpkgs#cpio"

mkdir -p "$VM_DIR"
if [ ! -s "$VM_DIR/vmlinuz-lts" ]; then
    echo "==> Fetching the Alpine $MACHINE_ARCH kernel"
    curl -fsSL -o "$VM_DIR/vmlinuz-lts.part" "$KERNEL_URL" \
        && mv "$VM_DIR/vmlinuz-lts.part" "$VM_DIR/vmlinuz-lts" \
        || fail "could not download $KERNEL_URL"
fi
if [ ! -s "$VM_DIR/$MINIROOTFS" ]; then
    echo "==> Fetching the Alpine $MACHINE_ARCH minirootfs"
    curl -fsSL -o "$VM_DIR/$MINIROOTFS" "$ALPINE_URL/$MINIROOTFS" \
        || fail "could not download $MINIROOTFS"
    curl -fsSL -o "$VM_DIR/$MINIROOTFS.sha256" "$ALPINE_URL/$MINIROOTFS.sha256" \
        || fail "could not download $MINIROOTFS.sha256"
    ( cd "$VM_DIR" && sha256sum -c --quiet "$MINIROOTFS.sha256" ) || {
        rm -f "$VM_DIR/$MINIROOTFS"
        fail "$MINIROOTFS does not match its published checksum"
    }
fi

VM_ROOT="$VM_DIR/root"
INITRAMFS="$VM_DIR/initramfs.cpio.gz"
if [ "$REBUILD" -eq 1 ] || [ ! -s "$INITRAMFS" ] || [ "$ASSET" -nt "$INITRAMFS" ] \
    || [ "$INITRAMFS" -nt "$VM_DIR/$MINIROOTFS" ]; then
    echo "==> Assembling the initramfs"
    rm -rf "$VM_ROOT"
    mkdir -p "$VM_ROOT/system/bin" "$VM_ROOT/system/$LIBDIR" "$VM_ROOT/system/etc"
    tar xzf "$VM_DIR/$MINIROOTFS" -C "$VM_ROOT"

    # The one chmod that matters: bionic's linker is the asset's PT_INTERP, and
    # the image stores it without the executable bit. Without this the kernel
    # answers EACCES ("Permission denied") before bionic ever runs.
    cp "$ANDROID_ROOT/system/bin/$LINKER" "$VM_ROOT/system/bin/$LINKER"
    cp "$ANDROID_ROOT"/system/$LIBDIR/*.so "$VM_ROOT/system/$LIBDIR/"
    cp -a "$ANDROID_ROOT"/system/etc/. "$VM_ROOT/system/etc/" 2>/dev/null || true
    chmod 755 "$VM_ROOT/system/bin/$LINKER"
    cp "$ASSET" "$VM_ROOT/herdr"
    chmod 755 "$VM_ROOT/herdr"

    cat > "$VM_ROOT/init" <<INIT
#!/bin/busybox sh
export PATH=/bin:/sbin
export HOME=/root
mkdir -p /root
/bin/busybox --install -s /bin
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
echo "=== kernel ==="
uname -m
echo "=== asset ==="
ls -l /herdr
echo "=== version ==="
/herdr --version
echo "=== version exit: \$? ==="
echo "=== default config ==="
/herdr --default-config > /tmp/default.toml 2>/tmp/default.err
status=\$?
echo "=== default config bytes: \$(wc -c < /tmp/default.toml) ==="
head -1 /tmp/default.toml
echo "=== default config exit: \$status ==="
echo "=== config check ==="
/herdr config check
echo "=== config check exit: \$? ==="
echo "=== completion ==="
/herdr completion bash > /tmp/herdr.bash 2>/tmp/completion.err
status=\$?
echo "=== completion bytes: \$(wc -c < /tmp/herdr.bash) ==="
echo "=== completion mentions: \$(grep -c _herdr /tmp/herdr.bash) ==="
echo "=== completion exit: \$status ==="
echo "=== done ==="
poweroff -f
INIT
    chmod 755 "$VM_ROOT/init"

    ( cd "$VM_ROOT" && find . -print0 | "$CPIO_BIN" --null -o --format=newc --quiet ) \
        | gzip -1 > "$INITRAMFS.part"
    mv "$INITRAMFS.part" "$INITRAMFS"
fi

SERIAL="$VM_DIR/serial.log"
echo "==> Booting the $MACHINE_ARCH kernel and exercising the $ABI asset"
set +e
timeout "$TIMEOUT" "$QEMU_BIN" "${QEMU_ARGS[@]}" -m 512 \
    -kernel "$VM_DIR/vmlinuz-lts" -initrd "$INITRAMFS" \
    -append "console=$CONSOLE rdinit=/init" -nographic -no-reboot \
    > "$SERIAL" 2>&1
STATUS=$?
set -e

sed 's/\r$//' "$SERIAL" | sed -n '/=== kernel ===/,/=== done ===/p'

[ "$STATUS" -eq 0 ] || fail "$QEMU_BIN_NAME exited with status $STATUS (see $SERIAL)"
tr -d '\r' < "$SERIAL" | grep -qx "$UNAME_ARCH" \
    || fail "the guest did not report $UNAME_ARCH (see $SERIAL)"
if grep -qE 'Permission denied|CANNOT LINK EXECUTABLE' "$SERIAL"; then
    fail "bionic refused the asset (see $SERIAL)"
fi

section() {
    sed -n "/=== $1 ===/,/=== $1 exit: /p" "$SERIAL" | tr -d '\r'
}

grep -qF "$EXPECT" "$SERIAL" || fail "expected '$EXPECT' from the asset (see $SERIAL)"
section version | grep -q '=== version exit: 0 ===' || fail "herdr --version did not exit 0"

section "default config" | grep -q '=== default config exit: 0 ===' \
    || fail "herdr --default-config did not exit 0"
DEFAULT_BYTES="$(section "default config" | sed -n 's/^=== default config bytes: \([0-9]*\) ===$/\1/p')"
[ "${DEFAULT_BYTES:-0}" -gt 10000 ] \
    || fail "herdr --default-config printed only ${DEFAULT_BYTES:-0} bytes"
section "default config" | grep -q '^# herdr configuration' \
    || fail "herdr --default-config did not print the configuration header"

section "config check" | grep -q '^config: ok$' \
    || fail "herdr config check did not accept the default configuration"
section "config check" | grep -q '=== config check exit: 0 ===' \
    || fail "herdr config check did not exit 0"

section completion | grep -q '=== completion exit: 0 ===' \
    || fail "herdr completion bash did not exit 0"
COMPLETION_BYTES="$(section completion | sed -n 's/^=== completion bytes: \([0-9]*\) ===$/\1/p')"
[ "${COMPLETION_BYTES:-0}" -gt 5000 ] \
    || fail "herdr completion bash printed only ${COMPLETION_BYTES:-0} bytes"
COMPLETION_HITS="$(section completion | sed -n 's/^=== completion mentions: \([0-9]*\) ===$/\1/p')"
[ "${COMPLETION_HITS:-0}" -gt 0 ] \
    || fail "the generated completion script never mentions _herdr"

grep -q '=== done ===' "$SERIAL" || fail "the guest never finished (see $SERIAL)"

echo "PASS: the $ABI asset ran on Linux $UNAME_ARCH under $QEMU_BIN_NAME and printed" \
    "'$EXPECT', ${DEFAULT_BYTES} bytes of default config, and" \
    "${COMPLETION_BYTES} bytes of bash completion after reading its config"
