#!/usr/bin/env bash
# Build the herdr terminal workspace manager for Termux/Android and stage it as
# per-ABI APK assets, so `herdr` is on PATH in every Termux session of this app.
#
#   ./build-herdr-termux.sh                    # build from ../herdr, stage assets
#   HERDR_DIR=/path/to/herdr ./build-herdr-termux.sh
#   HERDR_ABIS=arm64-v8a ./build-herdr-termux.sh
#
# Android only executes binaries built for bionic: the loader rejects a non-PIE
# ET_EXEC ("has unexpected e_type: 2"), requires a 64-byte-aligned TLS segment,
# and loads every executable through /system/bin/linker64 (a static-PIE musl
# binary crashes in the second relocation pass). So each ABI is built against
# the Android NDK for *-linux-android*, producing a normal bionic PIE.
#
# ABIs: arm64-v8a, armeabi-v7a and x86_64. They are linked against the NDK's
# API 24 stubs: herdr needs preadv64/openpty, which bionic only exports from
# Android 7.0, so the installer skips older devices.
#
# patches/herdr-armv7.patch makes the 32-bit build work: it maps the Rust
# armv7 target to zig's arm-linux-androideabi and teaches the checked-in
# bindgen output in crates/ghostty-vt/src/bindings.rs the 32-bit struct sizes.
#
# herdr itself does not target Android yet, and its vendored libghostty-vt only
# knows glibc/musl/darwin/windows targets. patches/herdr-android-port.patch adds
# both (Android treated as Linux, plus the zig target mapping); this script
# builds from a patched copy in build/ and never edits HERDR_DIR.
#
# Requirements: rustup (the channel pinned by herdr's rust-toolchain.toml), nix
# (for zig 0.16), and an Android NDK. The final link uses rust-lld, so the
# NDK's x86_64 clang is never executed and any host architecture works.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HERDR_DIR="${HERDR_DIR:-$SCRIPT_DIR/../herdr}"
ASSET_ROOT="$SCRIPT_DIR/app/src/main/assets/herdr"
BUILD_DIR="$SCRIPT_DIR/build/herdr-android"
HERDR_ABIS="${HERDR_ABIS:-arm64-v8a armeabi-v7a x86_64}"
ANDROID_API="${ANDROID_API:-24}"
PORT_PATCH="$SCRIPT_DIR/patches/herdr-android-port.patch"
ARMV7_PATCH="$SCRIPT_DIR/patches/herdr-armv7.patch"

[ -f "$HERDR_DIR/Cargo.toml" ] || {
    echo "error: no herdr checkout at $HERDR_DIR (set HERDR_DIR)" >&2
    exit 1
}
[ -f "$PORT_PATCH" ] || {
    echo "error: missing $PORT_PATCH" >&2
    exit 1
}
[ -f "$ARMV7_PATCH" ] || {
    echo "error: missing $ARMV7_PATCH" >&2
    exit 1
}
command -v rustup >/dev/null || {
    echo "error: rustup is required to install the pinned toolchain and Android targets" >&2
    exit 1
}
command -v nix >/dev/null || {
    echo "error: nix is required for zig 0.16" >&2
    exit 1
}

CHANNEL="$(sed -n 's/^channel = "\(.*\)"/\1/p' "$HERDR_DIR/rust-toolchain.toml")"
[ -n "$CHANNEL" ] || {
    echo "error: could not read the channel from $HERDR_DIR/rust-toolchain.toml" >&2
    exit 1
}
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$HERDR_DIR/Cargo.toml" | head -n1)"

# ABI -> "rust target ndk lib triple clang arch dynamic linker"
# The NDK spells the 32-bit ARM lib dir arm-linux-androideabi, and 32-bit
# binaries load through /system/bin/linker rather than linker64.
abi_targets() {
    case "$1" in
        arm64-v8a)
            echo "aarch64-linux-android aarch64-linux-android aarch64 /system/bin/linker64" ;;
        armeabi-v7a)
            echo "armv7-linux-androideabi arm-linux-androideabi arm /system/bin/linker" ;;
        x86_64)
            echo "x86_64-linux-android x86_64-linux-android x86_64 /system/bin/linker64" ;;
        *) return 1 ;;
    esac
}

ABIS=()
for abi in $HERDR_ABIS; do
    abi_targets "$abi" >/dev/null || {
        echo "error: unsupported ABI '$abi' (supported: arm64-v8a, armeabi-v7a, x86_64)" >&2
        exit 2
    }
    ABIS+=("$abi")
done

echo "==> Resolving zig 0.16 and a host C compiler"
ZIG_BIN="$(nix build --no-link --print-out-paths nixpkgs#zig_0_16)/bin/zig"
# nixpkgs#gcc has several outputs (the -man one has no bin/cc).
HOST_CC_BIN=""
while read -r out; do
    [ -x "$out/bin/cc" ] && HOST_CC_BIN="$out/bin"
done < <(nix build --no-link --print-out-paths nixpkgs#gcc)
[ -n "$HOST_CC_BIN" ] || {
    echo "error: could not resolve a host C compiler from nixpkgs#gcc" >&2
    exit 1
}

echo "==> Resolving the Android NDK"
if [ -n "${ANDROID_NDK_HOME:-}" ]; then
    NDK="$ANDROID_NDK_HOME"
else
    NDK=""
    for candidate in "${ANDROID_HOME:-$SCRIPT_DIR/.local-sdk}"/ndk/*; do
        [ -d "$candidate" ] && NDK="$candidate"
    done
    if [ -z "$NDK" ]; then
        echo "error: no Android NDK in the local SDK" >&2
        echo "       install one under \$ANDROID_HOME/ndk or set ANDROID_NDK_HOME" >&2
        exit 1
    fi
fi
[ -d "$NDK" ] || {
    echo "error: no Android NDK found (set ANDROID_NDK_HOME)" >&2
    exit 1
}
echo "    $NDK"

# The final link runs through rust-lld, which (unlike the NDK's x86_64 clang)
# runs natively on any host. It needs the NDK sysroot, the API stub libs, and
# clang's builtins (for libunwind), plus the bionic interpreter that makes the
# result a normal Android executable.
lld_link_args() { # <ndk lib triple> <clang arch> <dynamic linker>
    local libdir="$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/$1"
    local clang_lib
    clang_lib="$(ls -d "$NDK"/toolchains/llvm/prebuilt/linux-x86_64/lib/clang/*/lib/linux/$2 2>/dev/null | tail -n1)"
    [ -d "$clang_lib" ] || {
        echo "error: no clang builtins directory under $NDK" >&2
        exit 1
    }
    # rust-lld gets no crt objects from a driver, so add them explicitly: without
    # crtbegin_dynamic.o there is no _start and the entry point stays 0.
    local crtdir="$libdir/$ANDROID_API"
    [ -d "$crtdir" ] || {
        echo "error: the NDK has no API $ANDROID_API stubs for $1" >&2
        exit 1
    }
    printf '%s' "-C linker=rust-lld \
-C link-arg=--sysroot=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot \
-C link-arg=--dynamic-linker=$3 \
-C link-arg=-L$crtdir -C link-arg=-L$libdir -C link-arg=-L$clang_lib \
-C link-arg=$crtdir/crtbegin_dynamic.o -C link-arg=$crtdir/crt_pad_segment.o \
-C link-arg=$crtdir/crtend_android.o"
}

echo "==> Preparing a patched herdr source tree in build/herdr-android"
rm -rf "$BUILD_DIR/src"
mkdir -p "$BUILD_DIR/src"
(cd "$HERDR_DIR" && git archive HEAD) | tar -x -C "$BUILD_DIR/src"
(cd "$BUILD_DIR/src" && patch -p1 --batch --silent < "$PORT_PATCH")
(cd "$BUILD_DIR/src" && patch -p1 --batch --silent < "$ARMV7_PATCH")

mkdir -p "$ASSET_ROOT"

# Rebuilding the same source with the same toolchain must produce byte-identical
# binaries; a silent difference means something in the build (paths, timestamps,
# hash iteration) leaked into the output. The ledger lives under build/ so it is
# never committed, and the fingerprint makes an intentional toolchain change a
# new baseline instead of a false alarm.
REPRO_LEDGER="$BUILD_DIR/repro-hashes.txt"
SOURCE_SHA="$(cd "$HERDR_DIR" && git rev-parse HEAD)"
NDK_ID="$(basename "$NDK")"
RUSTC_VERSION="$(rustup run "$CHANNEL" rustc --version | tr -s ' ')"
REPRO_FAILURES=0

for abi in "${ABIS[@]}"; do
    read -r RUST_TARGET ZIG_TARGET CLANG_ARCH LINKER <<<"$(abi_targets "$abi")"

    echo "==> [$abi] Installing Rust $CHANNEL with the $RUST_TARGET std"
    rustup toolchain install "$CHANNEL" --profile minimal --target "$RUST_TARGET" >/dev/null

    TARGET_ENV="$(printf '%s' "$RUST_TARGET" | tr '[:lower:]-' '[:upper:]_')"
    echo "==> [$abi] Building herdr $VERSION for $RUST_TARGET"
    env \
        ZIG="$ZIG_BIN" \
        ANDROID_NDK_HOME="$NDK" \
        ANDROID_NDK_ROOT="$NDK" \
        "CARGO_TARGET_${TARGET_ENV}_LINKER=rust-lld" \
        RUSTFLAGS="$(lld_link_args "$ZIG_TARGET" "$CLANG_ARCH" "$LINKER")" \
        CARGO_TARGET_DIR="$BUILD_DIR/target" \
        PATH="$HOST_CC_BIN:$PATH" \
        bash -c 'cd "$0" && rustup run "$1" cargo build --release --target "$2"' \
        "$BUILD_DIR/src" "$CHANNEL" "$RUST_TARGET"

    BINARY_SHA="$(sha256sum "$BUILD_DIR/target/$RUST_TARGET/release/herdr" | cut -d' ' -f1)"
    FINGERPRINT="$VERSION $SOURCE_SHA $NDK_ID api$ANDROID_API $RUSTC_VERSION"
    PREVIOUS_SHA="$(awk -v abi="$abi" -v fp="$FINGERPRINT" \
        '$1 == abi && index($0, "\t" fp "\t") { print $NF }' "$REPRO_LEDGER" 2>/dev/null || true)"
    if [ -n "$PREVIOUS_SHA" ] && [ "$PREVIOUS_SHA" != "$BINARY_SHA" ]; then
        echo "error: [$abi] rebuilt binary differs from the previous build of" >&2
        echo "       the same source and toolchain" >&2
        echo "       previous: $PREVIOUS_SHA" >&2
        echo "       current:  $BINARY_SHA" >&2
        REPRO_FAILURES=$((REPRO_FAILURES + 1))
    elif [ -n "$PREVIOUS_SHA" ]; then
        echo "    reproducible: same sha256 as the previous build ($BINARY_SHA)"
    else
        echo "    build fingerprint recorded for future reproducibility checks"
    fi

    # Keep the old baseline on a mismatch, so the failure repeats until it is
    # investigated instead of being papered over by the next build.
    if [ -z "$PREVIOUS_SHA" ] || [ "$PREVIOUS_SHA" = "$BINARY_SHA" ]; then
        touch "$REPRO_LEDGER"
        awk -v abi="$abi" -v line="$abi\t$FINGERPRINT\t$BINARY_SHA" \
            '$1 != abi { print } END { print line }' "$REPRO_LEDGER" > "$REPRO_LEDGER.tmp"
        mv "$REPRO_LEDGER.tmp" "$REPRO_LEDGER"
    fi

    mkdir -p "$ASSET_ROOT/$abi"
    install -m 755 "$BUILD_DIR/target/$RUST_TARGET/release/herdr" "$ASSET_ROOT/$abi/herdr"
    # The marker the installer compares against must change whenever the binary
    # does, even for a rebuild of the same crate version, hence the content hash.
    BUILD_ID="$VERSION+$(sha256sum "$ASSET_ROOT/$abi/herdr" | cut -c1-12)"
    printf '%s\n' "$BUILD_ID" > "$ASSET_ROOT/$abi/version.txt"

    if command -v readelf >/dev/null 2>&1; then
        readelf -l "$ASSET_ROOT/$abi/herdr" | grep -i "interpreter" || true
    fi
    ls -lh "$ASSET_ROOT/$abi/herdr"
done

echo "==> Staged herdr at app/src/main/assets/herdr/{$(IFS=,; echo "${ABIS[*]}")}/herdr"
echo "    Rebuild the APK; the app installs the asset matching the device ABI to"
echo "    \$PREFIX/bin/herdr."

if [ "$REPRO_FAILURES" -ne 0 ]; then
    echo "error: $REPRO_FAILURES of ${#ABIS[@]} ABIs built non-deterministically" >&2
    exit 3
fi
