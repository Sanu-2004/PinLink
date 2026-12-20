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

## Quick install and release files

Use an original **ESP32-WROOM-32 DevKit V1 with 4 MB flash** and an Android phone. Start in the repository root in PowerShell after [installing the tools](docs/build-test-release.md#1-install-the-tools).

### 1. Build the artifacts folder

Git ignores `artifacts/`, so cloning the repository won't create it. For a test build, download and unzip **pinlink-esp32** and **pinlink-android** from the same successful [Actions run](https://github.com/Sanu-2004/PinLink/actions/workflows/ci.yml). The Android download is a **debug APK**. For a signed release, build both parts from the same checkout below.

```powershell
pio run -d firmware -e esp32
cd app
flutter pub get --enforce-lockfile
```

Stay in `app/` and follow [Create a signed production build](docs/build-test-release.md#4-create-a-signed-production-build) through **Signed APK for direct installation**. This runs `flutter build apk --release`, aligns the APK, signs it and verifies it. Keep the signing key private and reuse it for updates. After verification, collect the files with these commands.

```powershell
cd ..
$out = 'artifacts/pinlink-release'
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item firmware/.pio/build/esp32/bootloader.bin, firmware/.pio/build/esp32/partitions.bin, firmware/.pio/build/esp32/firmware.bin, app/build/signed/pinlink-release.apk -Destination $out -ErrorAction Stop
cd $out
Get-FileHash *.bin, *.apk -Algorithm SHA256
```

### 2. Flash the ESP32

Disconnect external loads. From `artifacts/pinlink-release/`, run `python -m serial.tools.list_ports` and replace `COM3` with your board's port. **Choose one command.**

**Blank board** — install all three binaries.

```powershell
python -m esptool --chip esp32 --port COM3 write_flash --flash_size 4MB 0x1000 bootloader.bin 0x8000 partitions.bin 0x20000 firmware.bin
```

**Existing PinLink board** — [back up first and verify the partition layout](docs/offline-v2.md#upgrade-without-losing-the-device). Only if it matches, update the application alone to preserve settings and pairing. Never erase flash for a routine update.

```powershell
python -m esptool --chip esp32 --port COM3 write_flash --flash_size keep 0x20000 firmware.bin
```

### 3. Install and pair

Copy `pinlink-release.apk` to the phone and open it, or run `adb install -r pinlink-release.apk` with USB debugging enabled. If Android reports a signature mismatch, rebuild with the original signing key. Uninstalling deletes local app data.

Power up the board, leave the GPIO27 touch pad untouched for two seconds, then hold it for two seconds and release. Open **PinLink → Devices → Scan nearby**, select your board and wait for verified sync. [Full pairing guide](docs/pairing-without-usb.md)

## Duration entry in PinLink 2.0.2

In duration fields, enter a plain number in the displayed unit or use `us`, `ms`, `s`, `min`, `hr`. For example, enter `20min` instead of `1200000` in a millisecond field. `12min 3s` equals `12*60*1000+3000` there. In a seconds field the equivalent is `12*60+3`. Multiplication and division precede addition and subtraction. Each product can contain one unit. Results must fit the original limits exactly. The calendar clock picker is unchanged. Stored values and the BLE protocol retain their original integer units.

Telegram timed ON accepts whole seconds, compound units and integer sums/products such as `1min 5s` or `2*30+5`. See [access and controls](docs/network-telegram.md).

## 🤖 AI-generated code disclaimer

I designed PinLink and tested it on my ESP32 and Android phone. I used OpenAI Codex to generate parts of the code, tests, and documentation.
