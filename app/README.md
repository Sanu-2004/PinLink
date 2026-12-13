# PinLink mobile app

Run Flutter commands from this directory. See the [build instructions](../docs/build.md)
for the pinned SDK and Android toolchain, and the [hardware checklist](../docs/hardware.md)
for BLE and GPIO acceptance.

Run flutter test for codec, widget, and simulated transport tests. With an Android
device or emulator running, run flutter test integration_test -d DEVICE_ID to include
SQLite and secure-storage plugin verification.
