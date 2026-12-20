# PinLink

**[Start here: build a home project with PinLink](docs/home-guide.md)** · [App glossary](docs/home-guide.md#11-glossary) · [Six worked examples](docs/home-guide.md#8-recipes)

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

## How PinLink was built

[Sanu-2004](https://github.com/Sanu-2004) created and leads PinLink. The project grew from their ideas for everyday home automation, their hardware setup and hands-on testing. They defined how the controller should behave, chose which features to build and used real-world feedback to guide each release.

OpenAI Codex assisted with software design, firmware and Flutter implementation, debugging, automated testing and documentation. The [project log](PROGRESS.md) records what was tested and which hardware checks remain open.

### Duration entry in PinLink 2.0.2

In duration fields, enter a plain number in the displayed unit or use `us`, `ms`, `s`, `min`, `hr`. For example, enter `20min` instead of `1200000` in a millisecond field. `12min 3s` equals `12*60*1000+3000` there. In a seconds field the equivalent is `12*60+3`. Multiplication and division precede addition and subtraction. Each product can contain one unit. Results must fit the original limits exactly. The calendar clock picker is unchanged. Stored values and the BLE protocol retain their original integer units.

Telegram timed ON accepts whole seconds, compound units and integer sums/products such as `1min 5s` or `2*30+5`. See [access and controls](docs/network-telegram.md).
