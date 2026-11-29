/*
 * personality(2) shim for run-herdr-android32.sh.
 *
 * Android's libc sets PER_LINUX32 at startup and aborts when the call fails,
 * which it does on aarch64 kernels built without 32-bit ARM support. QEMU
 * already reports a 32-bit guest through uname(2), so reporting success here
 * changes nothing the guest can observe beyond letting it continue.
 *
 * Loaded into qemu itself (LD_PRELOAD) and hidden from the guest with
 * `qemu-arm -U LD_PRELOAD`, because a 64-bit preload cannot be mapped into a
 * 32-bit guest.
 */
int personality(unsigned long persona) {
    (void) persona;
    return 0;
}
