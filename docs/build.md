# Build and install

See [Build, test, flash and release PinLink from source](build-test-release.md)
for toolchain setup, source builds, host tests, ESP32 flashing, and Android
debug and release packages. Use [Pair without USB](pairing-without-usb.md) for
touch pairing and reconnecting. The [hardware checklist](hardware.md) covers
wiring and physical acceptance.

If Android returns the GATT table of older firmware, reopen a fresh touch
window and scan again. PinLink also attempts a per-device cache refresh on
Android. Keep the app in the foreground during synchronization, especially
when the link negotiates a small MTU.
