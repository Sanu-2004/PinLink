# PinLink

PinLink connects an Android phone to an original ESP32 DevKit V1 / WROOM-32 over BLE.
The ESP32 owns the GPIO configuration and runs committed automation rules on its
own. The phone saves device layouts and configuration drafts locally.

- [Set up Wi-Fi, SNTP and Telegram, and review release limits](docs/network-telegram.md)
- [Configure offline modules, timers, clock and schedules](docs/offline-v2.md)
- [Pair an Android phone over Bluetooth without a computer](docs/pairing-without-usb.md)
- [Build, test, flash and sign PinLink from source](docs/build-test-release.md)
- [Wire the board and perform hardware acceptance](docs/hardware.md)
- [Reproduce the Android and ESP32 serial bench tests](docs/android-connection-log.md)
- [Read the wire protocol and message fixtures](protocol/README.md)
- [Review the design and threat model](docs/architecture.md)
- [Check implementation and verification status](PROGRESS.md)

The firmware provides digital I/O, ADC1, PWM, timed pulses, grouped outputs, and
local automation. The Android app includes Devices, Controls, Pins, Automation
and Settings. Open the GPIO27 touch window to pair directly with Android over
Bluetooth. The board remembers its bonded owner.
An iOS host project is included.
