#!/usr/bin/env bash
#
# Executes the staged armeabi-v7a herdr asset on a real 32-bit ARM Linux
# kernel, and asserts the version it prints.
#
# Why this works when the other 32-bit routes do not: bionic needs a kernel, not
# Android. Neither a 32-bit device nor Google's emulator is required, so this
# boots Alpine's armv7 kernel (vmlinuz-lts) and minirootfs in an initramfs under
# qemu-system-arm, which runs natively here (no box64 in the way). The
# minirootfs supplies busybox and musl for /init; /system/bin/linker and
# /system/lib come from the API 24 armeabi-v7a image that
# ./run-herdr-android32.sh provisions, so the kernel resolves the asset's
# PT_INTERP exactly as an Android device would and the asset reaches main().
#
# The older alternatives stay documented in ./run-herdr-android32.sh: qemu-arm
# user mode deadlocks in bionic's allocator on this host, and the classic-engine
# emulator panics in the guest kernel (its ldrex/strex sequences) before adb can
# push anything.
#
# Downloads ~11MB from dl-cdn.alpinelinux.org on first use; kernel, minirootfs
# and the assembled initramfs are cached under build/herdr-armv7-vm/.
#
# Usage: ./run-herdr-armv7-vm.sh [--rebuild-root]
#   --rebuild-root  re-extract the minirootfs and rebuild the initramfs
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ASSET="$SCRIPT_DIR/app/src/main/assets/herdr/armeabi-v7a/herdr"
VERSION_FILE="$SCRIPT_DIR/app/src/main/assets/herdr/armeabi-v7a/version.txt"
ENV_DIR="$SCRIPT_DIR/build/android32-sdk"
ROOT32="$ENV_DIR/root32"
VM_DIR="$SCRIPT_DIR/build/herdr-armv7-vm"
ALPINE_URL="https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/armv7"
KERNEL_URL="$ALPINE_URL/netboot/vmlinuz-lts"
MINIROOTFS="alpine-minirootfs-3.22.0-armv7.tar.gz"
TIMEOUT="${ARMv7_VM_TIMEOUT:-180}"

REBUILD=0
for arg in "$@"; do
    case "$arg" in
        --rebuild-root) REBUILD=1 ;;
        *) echo "error: unknown argument $arg" >&2; exit 2 ;;
    esac
done

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

[ -x "$ASSET" ] || {
    echo "error: no staged armeabi-v7a asset at $ASSET" >&2
    echo "       run ./build-herdr-termux.sh first" >&2
    exit 1
}
[ -f "$VERSION_FILE" ] || fail "no $VERSION_FILE to compare against"
[ -f "$ROOT32/system/bin/linker" ] || {
    echo "error: no 32-bit Android system image at $ROOT32" >&2
    echo "       run ./run-herdr-android32.sh --rebuild-env first" >&2
    exit 1
}
command -v nix >/dev/null || fail "nix is required for qemu-system-arm and cpio"

# version.txt is "<crate version>+<hash>"; the binary prints "herdr <version>".
EXPECT_VERSION="$(tr -d '\n' < "$VERSION_FILE")"
EXPECT="herdr ${EXPECT_VERSION%%+*}"

echo "==> Resolving qemu-system-arm and cpio"
QEMU_BIN="$(nix build --no-link --print-out-paths nixpkgs#qemu)/bin/qemu-system-arm"
CPIO_BIN="$(nix build --no-link --print-out-paths nixpkgs#cpio)/bin/cpio"
[ -x "$QEMU_BIN" ] || fail "no qemu-system-arm from nixpkgs#qemu"
[ -x "$CPIO_BIN" ] || fail "no cpio from nixpkgs#cpio"

mkdir -p "$VM_DIR"
if [ ! -s "$VM_DIR/vmlinuz-lts" ]; then
    echo "==> Fetching the Alpine armv7 kernel"
    curl -fsSL -o "$VM_DIR/vmlinuz-lts.part" "$KERNEL_URL" \
        && mv "$VM_DIR/vmlinuz-lts.part" "$VM_DIR/vmlinuz-lts" \
        || fail "could not download $KERNEL_URL"
fi
if [ ! -s "$VM_DIR/$MINIROOTFS" ]; then
    echo "==> Fetching the Alpine armv7 minirootfs"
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
    mkdir -p "$VM_ROOT/system/bin" "$VM_ROOT/system/lib" "$VM_ROOT/system/etc"
    tar xzf "$VM_DIR/$MINIROOTFS" -C "$VM_ROOT"

    # The one chmod that matters: bionic's linker is the asset's PT_INTERP, and
    # the image stores it without the executable bit. Without this the kernel
    # answers EACCES ("Permission denied") before bionic ever runs.
    cp "$ROOT32/system/bin/linker" "$VM_ROOT/system/bin/linker"
    cp "$ROOT32"/system/lib/*.so "$VM_ROOT/system/lib/"
    cp -a "$ROOT32"/system/etc/. "$VM_ROOT/system/etc/" 2>/dev/null || true
    chmod 755 "$VM_ROOT/system/bin/linker"
    cp "$ASSET" "$VM_ROOT/herdr"
    chmod 755 "$VM_ROOT/herdr"

    cat > "$VM_ROOT/init" <<'INIT'
#!/bin/busybox sh
export PATH=/bin:/sbin
/bin/busybox --install -s /bin
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
echo "=== kernel ==="
uname -m
echo "=== asset ==="
ls -l /herdr
echo "=== run ==="
/herdr --version
echo "=== exit: $? ==="
poweroff -f
INIT
    chmod 755 "$VM_ROOT/init"

    ( cd "$VM_ROOT" && find . -print0 | "$CPIO_BIN" --null -o --format=newc --quiet ) \
        | gzip -1 > "$INITRAMFS.part"
    mv "$INITRAMFS.part" "$INITRAMFS"
fi

SERIAL="$VM_DIR/serial.log"
echo "==> Booting the armv7 kernel and running the asset"
set +e
timeout "$TIMEOUT" "$QEMU_BIN" -M virt -cpu cortex-a15 -m 512 \
    -kernel "$VM_DIR/vmlinuz-lts" -initrd "$INITRAMFS" \
    -append "console=ttyAMA0 rdinit=/init" -nographic -no-reboot \
    > "$SERIAL" 2>&1
STATUS=$?
set -e

sed 's/\r$//' "$SERIAL" | sed -n '/=== kernel ===/,/=== exit: /p'

[ "$STATUS" -eq 0 ] || fail "qemu-system-arm exited with status $STATUS (see $SERIAL)"
grep -q 'armv7l' "$SERIAL" || fail "the guest did not report armv7l (see $SERIAL)"
if grep -qE 'Permission denied|CANNOT LINK EXECUTABLE' "$SERIAL"; then
    fail "bionic refused the asset (see $SERIAL)"
fi
grep -qF "$EXPECT" "$SERIAL" || fail "expected '$EXPECT' from the asset (see $SERIAL)"
grep -q '=== exit: 0 ===' "$SERIAL" || fail "the asset did not exit 0 (see $SERIAL)"

echo "PASS: the armeabi-v7a asset ran on Linux 6.12 armv7l and printed '$EXPECT'"
