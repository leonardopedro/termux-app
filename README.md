# Termux application

[![Build status](https://github.com/termux/termux-app/workflows/Build/badge.svg)](https://github.com/termux/termux-app/actions)
[![Testing status](https://github.com/termux/termux-app/workflows/Unit%20tests/badge.svg)](https://github.com/termux/termux-app/actions)
[![Join the chat at https://gitter.im/termux/termux](https://badges.gitter.im/termux/termux.svg)](https://gitter.im/termux/termux)
[![Join the Termux discord server](https://img.shields.io/discord/641256914684084234.svg?label=&logo=discord&logoColor=ffffff&color=5865F2)](https://discord.gg/HXpF69X)
[![Termux library releases at Jitpack](https://jitpack.io/v/termux/termux-app.svg)](https://jitpack.io/#termux/termux-app)


[Termux](https://termux.dev) is an Android terminal application and Linux environment.

Note that this repository is for the app itself (the user interface and the terminal emulation). For the packages installable inside the app, see [termux/termux-packages](https://github.com/termux/termux-packages).

Quick how-to about Termux package management is available at [Package Management](https://github.com/termux/termux-packages/wiki/Package-Management). It also has info on how to fix **`repository is under maintenance or down`** errors when running `apt` or `pkg` commands.

**We are looking for Termux Android application maintainers.**

***

**NOTICE: Termux may be unstable on Android 12+.** Android OS will kill any (phantom) processes greater than 32 (limit is for all apps combined) and also kill any processes using excessive CPU. You may get `[Process completed (signal 9) - press Enter]` message in the terminal without actually exiting the shell process yourself. Check the related issue [#2366](https://github.com/termux/termux-app/issues/2366), [issue tracker](https://issuetracker.google.com/u/1/issues/205156966), [phantom cached and empty processes docs](https://github.com/agnostic-apollo/Android-Docs/blob/master/en/docs/apps/processes/phantom-cached-and-empty-processes.md) and [this TLDR comment](https://github.com/termux/termux-app/issues/2366#issuecomment-1237468220) on how to disable trimming of phantom and excessive cpu usage processes. A proper docs page will be added later. An option to disable the killing should be available in Android 12L or 13, so upgrade at your own risk if you are on Android 11, specially if you are not rooted.

***

## Contents
- [emthin Document + Wayland Integration](#emthin-document--wayland-integration)
- [Installing on Android for a Teenager (F-Droid + Parental Lockdown)](#installing-on-android-for-a-teenager-f-droid--parental-lockdown)
- [Termux App and Plugins](#termux-app-and-plugins)
- [Installation](#installation)
- [Uninstallation](#uninstallation)
- [Important Links](#important-links)
- [Debugging](#debugging)
- [For Maintainers and Contributors](#for-maintainers-and-contributors)
- [Forking](#forking)
##
- [Sponsors and Funders](#sponsors-and-funders)
##

## emthin Document + Wayland Integration

This fork merges [emthin](https://github.com/voxell-tech/velyst) (`:emthin-core` from `../emthin/emthin-android`) directly into `com.termux` so both Termux terminal sessions and Wayland applications launched from the Termux shell render as document-authoritative `\app` figures on a live Typst page:

- **Terminal figures (`EmthinTermuxFigureView`)**: each `TerminalSession` is slotted into a `"termux:<handle>"` `\app` figure and rendered via `TerminalRenderer` -> RGBA -> `GpuRuntime.renderRgba` (EGL/GLES3 on hardware GPUs, automatic `ANativeWindow_lock` CPU fallback otherwise).
- **Embedded Wayland compositor (`EmthinWaylandBridge`)**: `TermuxService` starts emthin's `AF_UNIX` Wayland compositor at `<filesDir>/xdg-runtime/wayland-0`, and `TermuxShellEnvironment` exports `XDG_RUNTIME_DIR`, `WAYLAND_DISPLAY=wayland-0`, `XDG_SESSION_TYPE=wayland`, `XDG_CURRENT_DESKTOP=emthin`, `EMTHIN_WAYLAND_SOCKET`, `GDK_BACKEND=wayland`, `QT_QPA_PLATFORM=wayland`, `SDL_VIDEODRIVER=wayland`, `MOZ_ENABLE_WAYLAND=1`, and `EMTHIN_WL_DEMO`.
- **Auto-slotted Wayland windows (`EmthinWorkspaceView`)**: unbound `xdg_toplevel` clients opened from a shell are announced by `DocBridge.waylandTakePendingToplevels`, auto-slotted via `DocBridge.appendAppFigure`, configured by document geometry, and rendered through `WaylandSurfaceView` (`GpuRuntime` GPU + CPU fallback). Figures also support `inline: true` (with `align: "bottom" | "middle" | "top"` or `baseline: <pt>`) to flow directly inside reflowable paragraphs with automatic text wrapping and line-height expansion. A top bar lets you inspect/edit the Typst source (`Doc`), spawn another terminal figure (`+Term`), or toggle forced CPU fallback (`GPU/CPU`).
- **Comparison with `anland-termux`**: unlike a separate companion APK, embedding `:emthin-core` directly inside `com.termux` avoids cross-app `sharedUserId` / Binder FD forwarding, and `wl_shm` + `GpuRuntime` EGL/GLES3 with automatic CPU fallback runs across both GPU-accelerated and software-rendered environments.

### Local Build & Wayland Demo

```bash
./build-emthin-termux.sh
```

After installing `app/build/outputs/apk/debug/termux-app_apt-android-7-debug_arm64-v8a.apk`, run the bundled native Wayland client from any Termux shell:

```sh
"$EMTHIN_WL_DEMO" --app-id demo --title "Demo Window" --seconds 15 &
```

Automated Waydroid smoke launch:

```bash
adb shell am start -S -n com.termux/.app.TermuxActivity --ez com.termux.emthin.smoke true
adb logcat -d | grep emthinTermux
```

### herdr

[herdr](https://herdr.dev) is bundled into the APK per ABI, so it runs in any
Termux terminal session without installing a package. Stage the assets before
building the APK (the Gradle `verifyBundledHerdr` task fails the build when they
are missing):

```bash
./build-herdr-termux.sh     # builds ../herdr (HERDR_DIR overrides) and stages the assets
./build-emthin-termux.sh    # then build the APK as usual
```

The script builds `arm64-v8a`, `armeabi-v7a` and `x86_64` with the Android NDK against bionic
(`--target *-linux-android*`), provisioning zig 0.16 for the vendored
`libghostty-vt` and a host `cc` from nix. It needs an NDK (`ANDROID_NDK_HOME`, or
one under `$ANDROID_HOME/ndk`); the final link uses rust-lld, so the NDK's
x86_64 clang never has to run on the build host. Android cannot run a statically
linked musl build: the loader rejects a non-PIE `ET_EXEC`, requires a
64-byte-aligned TLS segment, and runs executables through `/system/bin/linker64`,
which crashes a static-PIE musl binary in its second relocation pass.

The binaries link against the NDK's API 24 stubs (herdr needs `preadv64` and
`openpty`), so the installer only places them on Android 7.0 or newer and skips
older devices with a log message. The 32-bit asset builds because
`patches/herdr-armv7.patch` maps the Rust `armv7` target to zig's
`arm-linux-androideabi` and gives herdr's checked-in bindgen output
(`crates/ghostty-vt/src/bindings.rs`) the 32-bit sizes, alignments and field
offsets of the vendored headers alongside the 64-bit ones; the 64-bit columns
are the values bindgen originally emitted.

herdr does not target Android itself, so the script builds from a patched copy
in `build/` (`patches/herdr-android-port.patch` treats Android as Linux and
teaches the vendored ghostty build about the Android zig targets); `HERDR_DIR`
is never modified. `verifyBundledHerdr` also parses each staged binary's ELF
program headers and fails when an asset has no `PT_INTERP` or a zero entry
point, which is the shape Android's loader refuses to run. The installer repeats
that check on the copied binary and refuses to install one without a
`/system/bin/linker*` interpreter.

The script also keeps a per-ABI hash ledger in `build/herdr-android/repro-hashes.txt`
keyed by source commit, version, NDK and rustc, and fails the run when a rebuild
from the same inputs produces a different binary.

On first launch (and after an app update) `TermuxInstaller` copies the asset for
the first ABI the device reports to `$PREFIX/bin/herdr` at mode `0700`; a marker
recording the ABI and the binary's content hash makes the copy a no-op when it is
already current. Devices whose ABIs have no staged asset keep no bundled herdr.
Then simply run:

```sh
herdr
```

herdr runs inside a Termux terminal figure: the document keeps hosting one figure
per session, and herdr's own splits stay inside that figure's terminal buffer.

#### Running the built assets

`./run-herdr-vm.sh --abi arm64-v8a|armeabi-v7a|x86_64` executes a staged asset
on a real Linux kernel of the same architecture, and checks that it does real
work rather than only starting. bionic needs a kernel, not Android, so the
script boots Alpine's kernel and minirootfs for that architecture in an
initramfs under `qemu-system-*` — natively for armv7, under TCG for arm64 and
x86_64 on this aarch64 host — with the matching image's `/system/bin/linker*`
and `/system/lib*` copied in from `build/android32-sdk/root64a`, `root32` or
`root64`. The kernel resolves the asset's `PT_INTERP` the way a device would,
and four commands are asserted, so a binary that only prints its version cannot
pass:

- `herdr --version` prints the version in `version.txt`;
- `herdr --default-config` renders ~16KB of configuration starting
  `# herdr configuration`;
- `herdr config check` reads and validates a config file and prints `config: ok`;
- `herdr completion bash` builds the CLI and generates ~94KB of completion.

```console
$ ./run-herdr-armv7-vm.sh
==> Booting the armv7 kernel and exercising the armeabi-v7a asset
=== kernel ===
armv7l
=== version ===
WARNING: linker: /herdr: unsupported flags DT_FLAGS_1=0x8000001
herdr 0.9.5
=== version exit: 0 ===
=== default config ===
=== default config bytes: 16394 ===
# herdr configuration
=== default config exit: 0 ===
=== config check ===
config: ok
=== config check exit: 0 ===
=== completion ===
=== completion bytes: 95943 ===
=== completion mentions: 3 ===
=== completion exit: 0 ===
PASS: the armeabi-v7a asset ran on Linux armv7l under qemu-system-arm and printed
'herdr 0.9.5', 16394 bytes of default config, and 95943 bytes of bash completion
after reading its config
```

`./run-herdr-armv7-vm.sh` is a wrapper for `--abi armeabi-v7a`. Each architecture
downloads the Alpine kernel and minirootfs (~11MB) once into
`build/herdr-<abi>-vm/`; the 64-bit runs also install their API 24 system image
(~300MB) with `sdkmanager` on first use (that step wants `java` on `PATH`).
`scripts/daily-check.sh` runs all three VM phases after the build and the loader
smoke test, so every ABI is executed daily rather than merely loaded, and no
Android device is needed for any of it.

`./run-herdr-android32.sh` remains the Android-image route for the 32-bit asset.
It provisions the API 24 `armeabi-v7a` system image (extracted to
`build/android32-sdk/root32`) and runs the staged armv7 asset through qemu-arm;
`--rebuild-env` re-downloads and re-extracts the image.

It does not complete on an aarch64 host whose kernel has no 32-bit ARM support:
that kernel rejects `personality(PER_LINUX32)`, which bionic treats as fatal (a
shim in `scripts/fakepers.c` gets past that), and bionic then deadlocks in its
startup under qemu-user, so herdr is loaded and never reaches `main`. The script
reports the timeout instead of pretending the run succeeded. `--smoke` is the
check that does pass here: it asserts bionic's linker accepted the asset and
resolved its libraries (`libc`, `libc++`, `libm`, `libnetd_client`) without
expecting `main` to run, and fails if the loader rejects the ELF.

Google's current emulator is not an alternative: the reachable SDK repositories
offer no `emulator` package at all, and 37.4.2 fetched by hand from Google's
`repository2-3.xml` rejects the image with `CPU Architecture 'arm' is not
supported by the QEMU2 emulator` — arm32 guests only ran on the removed classic
engine. Emulator 26.1.4 (build 4266726) still has it and does boot the image: it
needs a hand-written `emulator/package.xml` (the generic-details schema of the
cmdline-tools package) for `avdmanager` to build the AVD, a `platform-tools/`
directory in the SDK root for the classic engine's root check, and the kernel
arguments `ipv6.disable=1 nosmp` (without them the goldfish 3.4 kernel panics in
`inet6_init`). It then brings up arm32 Android — init parsing rc files, ueventd,
netd, bootanim, healthd — and appears in `adb devices` as `emulator-5554`, but
the guest kernel panics nondeterministically under nested TCG (in
`addrconf_init`, `do_fork`, `vm_munmap`, and in the kernel's own `ldrex`/`strex`
sequences) before herdr can be pushed and run, so the VM above is used instead.
The one physical device this work had access to reports
`ro.product.cpu.abilist32` as empty, so it cannot run the 32-bit asset either.

### Installing on Android for a Teenager (F-Droid + Parental Lockdown)

This guide assumes the app is published on F-Droid and starts from a standard Android phone or tablet (parent present to set private PINs):

1. **Switch to Developer mode (Developer options):**
   - Open **Settings → About phone** (Samsung: **About phone → Software information**), tap **Build number** **7 times**, and enter the lock screen PIN/pattern/password.
   - Open **Settings → System → Developer options**: optionally enable **Disable child process restrictions** (if shown on Android 14+) for background shell stability, and keep **USB debugging** **OFF**.
2. **Install F-Droid:**
   - Visit `https://f-droid.org` in the browser and tap **Download F-Droid** (`F-Droid.apk`).
   - Open `F-Droid.apk`, tap **Settings** when Android prompts about unknown apps, temporarily toggle **Allow from this source** **ON** for the browser, go back, and tap **Install**.
   - Launch **F-Droid**, wait for repository sync, and allow **Install unknown apps** for **F-Droid** when prompted.
3. **Install this app from F-Droid:**
   - Search for the app in **F-Droid**, open its listing, tap **Install**, and open it once so initial Termux bootstrap extraction completes.
4. **Enable automatic updates in Google Play Store and F-Droid:**
   - **Google Play Store:** **Profile icon → Settings → Network preferences → Auto-update apps → Over Wi-Fi only** (or **Over any network**).
   - **F-Droid:** **Settings → Updates** → set **Automatic update interval** (e.g., **Daily**), turn **ON** **Automatically fetch updates** (Wi-Fi) and **Automatically install updates** (Android 12+), then set **Settings → Apps → F-Droid → Battery → Unrestricted**.
5. **Block installing any extra `.apk` files outside Google Play Store and F-Droid:**
   - Open **Settings → Apps → Special app access → Install unknown apps**.
   - Set **Allow from this source** to **OFF** for every app (browsers, Files/file managers, messengers, email) **except F-Droid**.
   - Delete `F-Droid.apk` from **Downloads**.
   - Ensure **USB debugging** stays **OFF** (or switch **Developer options** **OFF** completely if you did not need the Android 14+ child-process toggle).
6. **Password-protect Google Play Store, F-Droid, and Settings:**
   - **Google Play Store:** **Profile icon → Settings → Family → Parental controls → ON** with a parent-only PIN, and **Settings → Authentication → Require authentication for purchases → For all purchases**. (With **Google Family Link**, also set **Require approval for → All content**.)
   - **F-Droid + Settings (App Lock):** F-Droid has no built-in launch password, and locking **Settings** is required so *Install unknown apps* cannot be re-enabled:
     - Use your phone's built-in **App Lock** (Xiaomi/OnePlus/Oppo/Realme/Huawei under **Settings → Security / Privacy / Apps → App Lock**) with a parent-only PIN (without the teenager's biometrics) to lock **Google Play Store**, **F-Droid**, and **Settings** (plus any vendor app store).
     - On devices without built-in App Lock (e.g. Pixel), either manage **Apps from unknown sources = OFF** and block **F-Droid** between parent check-ins via **Google Family Link** *(note: pauses F-Droid auto-updates until temporarily allowed)*, or install a Play Store **App Lock** utility and PIN-lock **Google Play Store**, **F-Droid**, and **Settings** before locking Play Store itself.
7. **Verify:** opening an `.apk` from Chrome/Files is blocked; opening Play Store, F-Droid, or Settings prompts for the parent PIN; opening this app launches normally without a PIN.

### Licensing

Upstream Termux notices remain in [LICENSE.md](LICENSE.md); `emthin` (GPL-3.0) attribution and native core source references are documented in [EMTHIN_NOTICE.md](EMTHIN_NOTICE.md) and [LICENSE.md](LICENSE.md).

## Termux App and Plugins

The core [Termux](https://github.com/termux/termux-app) app comes with the following optional plugin apps.

- [Termux:API](https://github.com/termux/termux-api)
- [Termux:Boot](https://github.com/termux/termux-boot)
- [Termux:Float](https://github.com/termux/termux-float)
- [Termux:Styling](https://github.com/termux/termux-styling)
- [Termux:Tasker](https://github.com/termux/termux-tasker)
- [Termux:Widget](https://github.com/termux/termux-widget)
##



## Installation

Latest version is `v0.118.3`.

**NOTICE: It is highly recommended that you update to `v0.118.0` or higher ASAP for various bug fixes, including a critical world-readable vulnerability reported [here](https://termux.github.io/general/2022/02/15/termux-apps-vulnerability-disclosures.html). See [below](#google-play-store-experimental-branch) for information regarding Termux on Google Play.**

Termux can be obtained through various sources listed below for **only** Android `>= 7` with full support for apps and packages.

Support for both app and packages was dropped for Android `5` and `6` on [2020-01-01](https://www.reddit.com/r/termux/comments/dnzdbs/end_of_android56_support_on_20200101/) at `v0.83`, however it was re-added just for the app *without any support for package updates* on [2022-05-24](https://github.com/termux/termux-app/pull/2740) via the [GitHub](#github) sources. Check [here](https://github.com/termux/termux-app/wiki/Termux-on-android-5-or-6) for the details.

The APK files of different sources are signed with different signature keys. The `Termux` app and all its plugins use the same [`sharedUserId`](https://developer.android.com/guide/topics/manifest/manifest-element) `com.termux` and so all their APKs installed on a device must have been signed with the same signature key to work together and so they must all be installed from the same source. Do not attempt to mix them together, i.e do not try to install an app or plugin from `F-Droid` and another one from a different source like `GitHub`. Android Package Manager will also normally not allow installation of APKs with different signatures and you will get errors on installation like `App not installed`, `Failed to install due to an unknown error`, `INSTALL_FAILED_UPDATE_INCOMPATIBLE`, `INSTALL_FAILED_SHARED_USER_INCOMPATIBLE`, `signatures do not match previously installed version`, etc. This restriction can be bypassed with root or with custom roms.

If you wish to install from a different source, then you must **uninstall any and all existing Termux or its plugin app APKs** from your device first, then install all new APKs from the same new source. Check [Uninstallation](#uninstallation) section for details. You may also want to consider [Backing up Termux](https://wiki.termux.dev/wiki/Backing_up_Termux) before the uninstallation so that you can restore it after re-installing from Termux different source.

In the following paragraphs, *"bootstrap"* refers to the minimal packages that are shipped with the `termux-app` itself to start a working shell environment. Its zips are built and released [here](https://github.com/termux/termux-packages/releases).

### F-Droid

Termux application can be obtained from `F-Droid` from [here](https://f-droid.org/en/packages/com.termux/).

You **do not** need to download the `F-Droid` app (via the `Download F-Droid` link) to install Termux. You can download the Termux APK directly from the site by clicking the `Download APK` link at the bottom of each version section.

It usually takes a few days (or even a week or more) for updates to be available on `F-Droid` once an update has been released on `GitHub`. The `F-Droid` releases are built and published by `F-Droid` once they [detect](https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/com.termux.yml) a new `GitHub` release. The Termux maintainers **do not** have any control over the building and publishing of the Termux apps on `F-Droid`. Moreover, the Termux maintainers also do not have access to the APK signing keys of `F-Droid` releases, so we cannot release an APK ourselves on `GitHub` that would be compatible with `F-Droid` releases.

The `F-Droid` app often may not notify you of updates and you will manually have to do a pull down swipe action in the `Updates` tab of the app for it to check updates. Make sure battery optimizations are disabled for the app, check https://dontkillmyapp.com/ for details on how to do that.

Only a universal APK is released, which will work on all supported architectures. The APK and bootstrap installation size will be `~180MB`. `F-Droid` does [not support](https://github.com/termux/termux-app/pull/1904) architecture specific APKs.

### GitHub

Termux application can be obtained on `GitHub` either from [`GitHub Releases`](https://github.com/termux/termux-app/releases) for version `>= 0.118.0` or from [`GitHub Build Action`](https://github.com/termux/termux-app/actions/workflows/debug_build.yml?query=branch%3Amaster+event%3Apush) workflows. **For android `>= 7`, only install `apt-android-7` variants. For android `5` and `6`, only install `apt-android-5` variants.**

The APKs for `GitHub Releases` will be listed under `Assets` drop-down of a release. These are automatically attached when a new version is released.

The APKs for `GitHub Build` action workflows will be listed under `Artifacts` section of a workflow run. These are created for each commit/push done to the repository and can be used by users who don't want to wait for releases and want to try out the latest features immediately or want to test their pull requests. Note that for action workflows, you need to be [**logged into a `GitHub` account**](https://github.com/login) for the `Artifacts` links to be enabled/clickable. If you are using the [`GitHub` app](https://github.com/mobile), then make sure to open workflow link in a browser like Chrome or Firefox that has your GitHub account logged in since the in-app browser may not be logged in.

The APKs for both of these are [`debuggable`](https://developer.android.com/studio/debug) and are compatible with each other but they are not compatible with other sources.

Both universal and architecture specific APKs are released. The APK and bootstrap installation size will be `~180MB` if using universal and `~120MB` if using architecture specific. Check [here](https://github.com/termux/termux-app/issues/2153) for details.

**Security warning**: APK files on GitHub are signed with a test key that has been [shared with community](https://github.com/termux/termux-app/blob/master/app/testkey_untrusted.jks). This IS NOT an official developer key and everyone can use it to generate releases for own testing. Be very careful when using Termux GitHub builds obtained elsewhere except https://github.com/termux/termux-app. Everyone is able to use it to forge a malicious Termux update installable over the GitHub build. Think twice about installing Termux builds distributed via Telegram or other social media. If your device get caught by malware, we will not be able to help you.

The [test key](https://github.com/termux/termux-app/blob/master/app/testkey_untrusted.jks) shall not be used to impersonate @termux and can't be used for this anyway. This key is not trusted by us and it is quite easy to detect its use in user generated content.

<details>
<summary>Keystore information</summary>

```
Alias name: alias
Creation date: Oct 4, 2019
Entry type: PrivateKeyEntry
Certificate chain length: 1
Certificate[1]:
Owner: CN=APK Signer, OU=Earth, O=Earth
Issuer: CN=APK Signer, OU=Earth, O=Earth
Serial number: 29be297b
Valid from: Wed Sep 04 02:03:24 EEST 2019 until: Tue Oct 26 02:03:24 EEST 2049
Certificate fingerprints:
         SHA1: 51:79:55:EA:BF:69:FC:05:7C:41:C7:D3:79:DB:BC:EF:20:AD:85:F2
         SHA256: B6:DA:01:48:0E:EF:D5:FB:F2:CD:37:71:B8:D1:02:1E:C7:91:30:4B:DD:6C:4B:F4:1D:3F:AA:BA:D4:8E:E5:E1
Signature algorithm name: SHA1withRSA (disabled)
Subject Public Key Algorithm: 2048-bit RSA key
Version: 3
```

</details>

### Google Play Store **(Experimental branch)**

There is currently a build of Termux available on Google Play for Android 11+ devices, with extensive adjustments in order to pass policy requirements there. This is under development and has missing functionality and bugs (see [here](https://github.com/termux-play-store/) for status updates) compared to the stable F-Droid build, which is why most users who can should still use F-Droid or GitHub build as mentioned above.

Currently, Google Play will try to update installations away from F-Droid ones. Updating will still fail as [sharedUserId](https://developer.android.com/guide/topics/manifest/manifest-element#uid) has been removed. A planned 0.118.1 F-Droid release will fix this by setting a higher version code than used for the PlayStore app. Meanwhile, to prevent Google Play from attempting to download and then fail to install the Google Play releases over existing installations, you can open the Termux apps pages on Google Play and then click on the 3 dots options button in the top right and then disable the Enable auto update toggle. However, the Termux apps updates will still show in the PlayStore app updates list.

If you want to help out with testing the Google Play build (or cannot install Termux from other sources), be aware that it's built from a separate repository (https://github.com/termux-play-store/) - be sure to report issues [there](https://github.com/termux-play-store/termux-issues/issues/new/choose), as any issues encountered might very well be specific to that repository.

## Uninstallation

Uninstallation may be required if a user doesn't want Termux installed in their device anymore or is switching to a different [install source](#installation). You may also want to consider [Backing up Termux](https://wiki.termux.com/wiki/Backing_up_Termux) before the uninstallation.

To uninstall Termux completely, you must uninstall **any and all existing Termux or its plugin app APKs** listed in [Termux App and Plugins](#termux-app-and-plugins).

Go to `Android Settings` -> `Applications` and then look for those apps. You can also use the search feature if it’s available on your device and search `termux` in the applications list.

Even if you think you have not installed any of the plugins, it's strongly suggested to go through the application list in Android settings and double-check.
##



## Important Links

### Community
All community links are available [here](https://wiki.termux.com/wiki/Community).

The main ones are the following.

- [Termux Reddit community](https://reddit.com/r/termux)
- [Termux User Matrix Channel](https://matrix.to/#/#termux_termux:gitter.im) ([Gitter](https://gitter.im/termux/termux))
- [Termux Dev Matrix Channel](https://matrix.to/#/#termux_dev:gitter.im) ([Gitter](https://gitter.im/termux/dev))
- [Termux X (Twitter)](https://twitter.com/termuxdevs)
- [Termux Support Email](mailto:support@termux.dev)

### Wikis

- [Termux Wiki](https://wiki.termux.com/wiki/)
- [Termux App Wiki](https://github.com/termux/termux-app/wiki)
- [Termux Packages Wiki](https://github.com/termux/termux-packages/wiki)

### Miscellaneous
- [FAQ](https://wiki.termux.com/wiki/FAQ)
- [Termux File System Layout](https://github.com/termux/termux-packages/wiki/Termux-file-system-layout)
- [Differences From Linux](https://wiki.termux.com/wiki/Differences_from_Linux)
- [Package Management](https://wiki.termux.com/wiki/Package_Management)
- [Remote Access](https://wiki.termux.com/wiki/Remote_Access)
- [Backing up Termux](https://wiki.termux.com/wiki/Backing_up_Termux)
- [Terminal Settings](https://wiki.termux.com/wiki/Terminal_Settings)
- [Touch Keyboard](https://wiki.termux.com/wiki/Touch_Keyboard)
- [Android Storage and Sharing Data with Other Apps](https://wiki.termux.com/wiki/Internal_and_external_storage)
- [Android APIs](https://wiki.termux.com/wiki/Termux:API)
- [Moved Termux Packages Hosting From Bintray to IPFS](https://github.com/termux/termux-packages/issues/6348)
- [Running Commands in Termux From Other Apps via `RUN_COMMAND` intent](https://github.com/termux/termux-app/wiki/RUN_COMMAND-Intent)
- [Termux and Android 10](https://github.com/termux/termux-packages/wiki/Termux-and-Android-10)


### Terminal

<details>
<summary></summary>

### Terminal resources

- [XTerm control sequences](https://invisible-island.net/xterm/ctlseqs/ctlseqs.html)
- [vt100.net](https://vt100.net/)
- [Terminal codes (ANSI and terminfo equivalents)](https://wiki.bash-hackers.org/scripting/terminalcodes)

### Terminal emulators

- VTE (libvte): Terminal emulator widget for GTK+, mainly used in gnome-terminal. [Source](https://github.com/GNOME/vte), [Open Issues](https://bugzilla.gnome.org/buglist.cgi?quicksearch=product%3A%22vte%22+), and [All (including closed) issues](https://bugzilla.gnome.org/buglist.cgi?bug_status=RESOLVED&bug_status=VERIFIED&chfield=resolution&chfieldfrom=-2000d&chfieldvalue=FIXED&product=vte&resolution=FIXED).

- iTerm 2: OS X terminal application. [Source](https://github.com/gnachman/iTerm2), [Issues](https://gitlab.com/gnachman/iterm2/issues) and [Documentation](https://iterm2.com/documentation.html) (which includes [iTerm2 proprietary escape codes](https://iterm2.com/documentation-escape-codes.html)).

- Konsole: KDE terminal application. [Source](https://projects.kde.org/projects/kde/applications/konsole/repository), in particular [tests](https://projects.kde.org/projects/kde/applications/konsole/repository/revisions/master/show/tests), [Bugs](https://bugs.kde.org/buglist.cgi?bug_severity=critical&bug_severity=grave&bug_severity=major&bug_severity=crash&bug_severity=normal&bug_severity=minor&bug_status=UNCONFIRMED&bug_status=NEW&bug_status=ASSIGNED&bug_status=REOPENED&product=konsole) and [Wishes](https://bugs.kde.org/buglist.cgi?bug_severity=wishlist&bug_status=UNCONFIRMED&bug_status=NEW&bug_status=ASSIGNED&bug_status=REOPENED&product=konsole).

- hterm: JavaScript terminal implementation from Chromium. [Source](https://github.com/chromium/hterm), including [tests](https://github.com/chromium/hterm/blob/master/js/hterm_vt_tests.js), and [Google group](https://groups.google.com/a/chromium.org/forum/#!forum/chromium-hterm).

- xterm: The grandfather of terminal emulators. [Source](https://invisible-island.net/datafiles/release/xterm.tar.gz).

- Connectbot: Android SSH client. [Source](https://github.com/connectbot/connectbot)

- Android Terminal Emulator: Android terminal app which Termux terminal handling is based on. Inactive. [Source](https://github.com/jackpal/Android-Terminal-Emulator).
</details>

##



### Debugging

You can help debug problems of the `Termux` app and its plugins by setting appropriate `logcat` `Log Level` in `Termux` app settings -> `<APP_NAME>` -> `Debugging` -> `Log Level` (Requires `Termux` app version `>= 0.118.0`). The `Log Level` defaults to `Normal` and log level `Verbose` currently logs additional information. Its best to revert log level to `Normal` after you have finished debugging since private data may otherwise be passed to `logcat` during normal operation and moreover, additional logging increases execution time.

The plugin apps **do not execute the commands themselves** but send execution intents to `Termux` app, which has its own log level which can be set in `Termux` app settings -> `Termux` -> `Debugging` -> `Log Level`. So you must set log level for both `Termux` and the respective plugin app settings to get all the info.

Once log levels have been set, you can run the `logcat` command in `Termux` app terminal to view the logs in realtime (`Ctrl+c` to stop) or use `logcat -d > logcat.txt` to take a dump of the log. You can also view the logs from a PC over `ADB`. For more information, check official android `logcat` guide [here](https://developer.android.com/studio/command-line/logcat).

Moreover, users can generate termux files `stat` info and `logcat` dump automatically too with terminal's long hold options menu `More` -> `Report Issue` option and selecting `YES` in the prompt shown to add debug info. This can be helpful for reporting and debugging other issues. If the report generated is too large, then `Save To File` option in context menu (3 dots on top right) of `ReportActivity` can be used and the file viewed/shared instead.

Users must post complete report (optionally without sensitive info) when reporting issues. Issues opened with **(partial) screenshots of error reports** instead of text will likely be automatically closed/deleted.

##### Log Levels

- `Off` - Log nothing.
- `Normal` - Start logging error, warn and info messages and stacktraces.
- `Debug` - Start logging debug messages.
- `Verbose` - Start logging verbose messages.
##



## For Maintainers and Contributors

The [termux-shared](termux-shared) library was added in [`v0.109`](https://github.com/termux/termux-app/releases/tag/v0.109). It defines shared constants and utils of the Termux app and its plugins. It was created to allow for the removal of all hardcoded paths in the Termux app. Some of the termux plugins are using this as well and rest will in future. If you are contributing code that is using a constant or a util that may be shared, then define it in `termux-shared` library if it currently doesn't exist and reference it from there. Update the relevant changelogs as well. Pull requests using hardcoded values **will/should not** be accepted. Termux app and plugin specific classes must be added under `com.termux.shared.termux` package and general classes outside it. The [`termux-shared` `LICENSE`](termux-shared/LICENSE.md) must also be checked and updated if necessary when contributing code. The licenses of any external library or code must be honoured.

The main Termux constants are defined by [`TermuxConstants`](https://github.com/termux/termux-app/blob/master/termux-shared/src/main/java/com/termux/shared/termux/TermuxConstants.java) class. It also contains information on how to fork Termux or build it with your own package name. Changing the package name will require building the bootstrap zip packages and other packages with the new `$PREFIX`, check [Building Packages](https://github.com/termux/termux-packages/wiki/Building-packages) for more info.

Check [Termux Libraries](https://github.com/termux/termux-app/wiki/Termux-Libraries) for how to import termux libraries in plugin apps and [Forking and Local Development](https://github.com/termux/termux-app/wiki/Termux-Libraries#forking-and-local-development) for how to update termux libraries for plugins.

The `versionName` in `build.gradle` files of Termux and its plugin apps must follow the [semantic version `2.0.0` spec](https://semver.org/spec/v2.0.0.html) in the format `major.minor.patch(-prerelease)(+buildmetadata)`. When bumping `versionName` in `build.gradle` files and when creating a tag for new releases on GitHub, make sure to include the patch number as well, like `v0.1.0` instead of just `v0.1`. The `build.gradle` files and `attach_debug_apks_to_release` workflow validates the version as well and the build/attachment will fail if `versionName` does not follow the spec.

### Commit Messages Guidelines

Commit messages **must** use the [Conventional Commits](https://www.conventionalcommits.org) spec so that chagelogs as per the [Keep a Changelog](https://github.com/olivierlacan/keep-a-changelog) spec can automatically be generated by the [`create-conventional-changelog`](https://github.com/termux/create-conventional-changelog) script, check its repo for further details on the spec. **The first letter for `type` and `description` must be capital and description should be in the present tense.** The space after the colon `:` is necessary. For a breaking change, add an exclamation mark `!` before the colon `:`, so that it is highlighted in the chagelog automatically.

```
<type>[optional scope]: <description>

[optional body]

[optional footer(s)]
```

**Only the `types` listed below must be used exactly as they are used in the changelog headings.** For example, `Added: Add foo`, `Added|Fixed: Add foo and fix bar`, `Changed!: Change baz as a breaking change`, etc. You can optionally add a scope as well, like `Fixed(terminal): Fix some bug`. **Do not use anything else as type, like `add` instead of `Added`, etc.**

- **Added** for new features.
- **Changed** for changes in existing functionality.
- **Deprecated** for soon-to-be removed features.
- **Removed** for now removed features.
- **Fixed** for any bug fixes.
- **Security** in case of vulnerabilities.
##



## Forking

- Check [`TermuxConstants`](https://github.com/termux/termux-app/blob/master/termux-shared/src/main/java/com/termux/shared/termux/TermuxConstants.java) javadocs for instructions on what changes to make in the app to change package name.
- You also need to recompile bootstrap zip for the new package name. Check [building bootstrap](https://github.com/termux/termux-packages/wiki/For-maintainers#build-bootstrap-archives), [here](https://github.com/termux/termux-app/issues/1983) and [here](https://github.com/termux/termux-app/issues/2081#issuecomment-865280111).
- Currently, not all plugins use `TermuxConstants` from `termux-shared` library and have hardcoded `com.termux` values and will need to be manually patched.
- If forking termux plugins, check [Forking and Local Development](https://github.com/termux/termux-app/wiki/Termux-Libraries#forking-and-local-development) for info on how to use termux libraries for plugins.
##



## Sponsors and Funders

[<img alt="GitHub Accelerator" width="25%" src="site/assets/sponsors/github.png" />](https://github.com)  
*[GitHub Accelerator](https://github.com/accelerator) ([1](https://github.blog/2023-04-12-github-accelerator-our-first-cohort-and-whats-next))*

&nbsp;

[<img alt="GitHub Secure Open Source Fund" width="25%" src="site/assets/sponsors/github.png" />](https://github.com)  
*[GitHub Secure Open Source Fund](https://resources.github.com/github-secure-open-source-fund) ([1](https://github.blog/open-source/maintainers/securing-the-supply-chain-at-scale-starting-with-71-important-open-source-projects), [2](https://termux.dev/en/posts/general/2025/08/11/termux-selected-for-github-secure-open-source-fund-session-2.html))*

&nbsp;

[<img alt="NLnet NGI Mobifree" width="25%" src="site/assets/sponsors/nlnet-ngi-mobifree.png" />](https://nlnet.nl/mobifree)  
*[NLnet NGI Mobifree](https://nlnet.nl/mobifree) ([1](https://nlnet.nl/news/2024/20241111-NGI-Mobifree-grants.html), [2](https://termux.dev/en/posts/general/2024/11/11/termux-selected-for-nlnet-ngi-mobifree-grant.html))*

&nbsp;

[<img alt="Cloudflare" width="25%" src="site/assets/sponsors/cloudflare.png" />](https://www.cloudflare.com)  
*[Cloudflare](https://www.cloudflare.com) ([1](https://packages-cf.termux.dev))*
