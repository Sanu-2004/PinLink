# Build, test, flash and release PinLink from source

This guide builds the firmware and Android app from this repository. Start at
the repository root. The commands use Windows PowerShell and `COM3` as the
ESP32 port. On Linux or macOS, substitute the board's serial device, such as
`/dev/ttyUSB0` on Linux, and use the corresponding SDK executables.

## 1. Install the tools

- Install Git, Python 3.12 and a C11 compiler. The firmware host runner uses
  Bash and `cc` by default. On native Windows you can use the Zig alternative
  in [Run firmware tests](#run-firmware-tests).
- Install Flutter stable **3.38.10** and put its `bin` directory on `PATH`.
  Install JDK 21 and Android Studio or the Android SDK command-line tools.
- Set `JAVA_HOME` and `ANDROID_HOME` to the actual JDK and SDK directories.
  Add the JDK's `bin`, the SDK's `platform-tools`, and the SDK command-line
  tools directory to `PATH` so `keytool`, `jarsigner`, `adb` and `sdkmanager`
  resolve. Run the following commands from the repository root.

~~~powershell
flutter --version
flutter doctor -v
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install platformio==6.1.19 pyserial==3.5 esptool==4.11.0
sdkmanager --licenses
sdkmanager "platform-tools" "platforms;android-33" "platforms;android-34" "platforms;android-35" "platforms;android-36" "build-tools;35.0.0" "build-tools;36.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
~~~

The first builds download pinned platform and package dependencies. Normal
PinLink operation after installation is local over Bluetooth.

## 2. Build and check the ESP32

Use the original ESP32 DevKit V1 / ESP32-WROOM-32 board target. PlatformIO loads
the pinned Espressif platform, ESP-IDF and the partition table from
[`firmware/platformio.ini`](../firmware/platformio.ini).

~~~powershell
pio run -d firmware -e esp32
~~~

The build writes these files under `firmware/.pio/build/esp32/`.

| File | Flash address |
| --- | --- |
| `bootloader.bin` | `0x1000` |
| `partitions.bin` | `0x8000` |
| `firmware.bin` | `0x20000` |

### Run firmware tests

From the repository root, run the host tests after PlatformIO has installed
ESP-IDF. Use a Bash shell with a C11 compiler on its `PATH`.

~~~bash
CC=cc bash scripts/firmware-host.sh
~~~

For native Windows with Zig 0.15.2 on `PATH`, use these PowerShell commands.
Use the same `PLATFORMIO_CORE_DIR` that you used for the build, or leave it
unset for PlatformIO's default.

~~~powershell
$pioCore = if ($env:PLATFORMIO_CORE_DIR) { $env:PLATFORMIO_CORE_DIR } else { Join-Path $env:USERPROFILE '.platformio' }
$cjson = Join-Path $pioCore 'packages/framework-espidf/components/json/cJSON'
zig cc -std=c11 -Wall -Wextra -Werror -Ifirmware/main -Ifirmware/test/fakes "-I$cjson" firmware/main/core.c firmware/main/automation.c firmware/main/wire.c firmware/main/config.c firmware/test/host.c "$cjson/cJSON.c" -lm -o firmware/.pio/pinlink-host.exe
if ($LASTEXITCODE -ne 0) { throw 'Firmware host compilation failed.' }
& firmware/.pio/pinlink-host.exe
~~~

These tests simulate GPIO, clock and NVS. For physical checks, use the
[hardware checklist](hardware.md#evidence-checklist).

### Flash the firmware built from source

1. Unpower the board before removing any GPIO loads. Connect it to the computer
   with a USB **data** cable and find its port.
2. Close other serial monitors, then flash using either command below. Wait for
   the tool to verify the write. If automatic bootloader entry fails, hold the
   board's **BOOT** button during the uploader's connection attempt and
   release it once the tool connects.

~~~powershell
python -m serial.tools.list_ports
pio run -d firmware -e esp32 -t upload --upload-port COM3
~~~

To program the three freshly built files directly, run this from the repository
root.

~~~powershell
python -m esptool --chip esp32 --port COM3 write_flash --flash_size 4MB 0x1000 firmware/.pio/build/esp32/bootloader.bin 0x8000 firmware/.pio/build/esp32/partitions.bin 0x20000 firmware/.pio/build/esp32/firmware.bin
~~~

Run `pio device monitor --port COM3 --baud 115200` to see the boot log. Send
`STATUS` followed by a newline to check the current state. Close the monitor
before flashing again. Routine updates with the same partition
map preserve the PinLink data in NVS. Erasing all flash clears it.

After flashing, unplug the data cable and power the board from a charger if desired.
Use [the Bluetooth-only pairing guide](pairing-without-usb.md) to enroll the
Android phone. The production firmware supports a physical touch window. The
serial GPIO and pairing commands used in bench tests live in a separate test
project.

## 3. Debug, test and install the Android app

Open a terminal at the repository root, then run these commands inside `app/`.

~~~powershell
Set-Location app
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub
flutter test --no-pub
flutter devices
~~~

Start an Android emulator in Android Studio Device Manager for the integration
tests. Replace `emulator-5554` with the ID from `flutter devices`.

~~~powershell
flutter test integration_test -d emulator-5554 --no-pub
flutter run -d emulator-5554
~~~

The integration suite uses simulated BLE and tests the real Android SQLite and
secure-storage plugins. Check actual BLE, GPIO and local rule execution on the
physical board separately.

For a physical Android debug installation, enable USB debugging, authorize the
computer on the phone, then build and install the debug APK.

~~~powershell
adb devices -l
flutter build apk --debug --no-pub
adb -s YOUR_DEVICE_ID install -r build/app/outputs/flutter-apk/app-debug.apk
~~~

Replace `YOUR_DEVICE_ID` with the phone ID printed by ADB. To test the APK
without USB debugging, transfer it to the phone, open it in the file manager
and allow installs from that source when Android prompts.

## 4. Create a signed production build

These commands run inside `app/`. Keep the private release key and its
password outside the repository. Generate the key once and use it for later
sideload updates. For Google Play, use the upload key registered for the app.
The current project leaves release signing to the commands below.

Set `$keyStore` to a path inside an existing private directory. Skip the
`keytool` command when you already have the correct key. The tools prompt for
the password.

~~~powershell
$keyStore = 'C:\private\pinlink-release.p12'
keytool -genkeypair -storetype PKCS12 -keystore $keyStore -alias pinlink -keyalg RSA -keysize 2048 -validity 10000
$buildTools = Join-Path $env:ANDROID_HOME 'build-tools\36.0.0'
New-Item -ItemType Directory -Force build/signed | Out-Null
~~~

### Signed APK for direct installation

~~~powershell
flutter build apk --release
& "$buildTools\zipalign.exe" -P 16 -f 4 build/app/outputs/flutter-apk/app-release.apk build/signed/pinlink-aligned.apk
& "$buildTools\apksigner.bat" sign --ks $keyStore --ks-key-alias pinlink --out build/signed/pinlink-release.apk build/signed/pinlink-aligned.apk
& "$buildTools\apksigner.bat" verify --verbose --print-certs build/signed/pinlink-release.apk
& "$buildTools\zipalign.exe" -c -P 16 4 build/signed/pinlink-release.apk
~~~

Install `build/signed/pinlink-release.apk` through the phone's file manager,
or run the following if using a USB debug connection.

~~~powershell
adb -s YOUR_DEVICE_ID install -r build/signed/pinlink-release.apk
~~~

An Android update needs the same package ID and signing certificate. Test on a
clean phone or one already using the same signing key. Removing a debug
install to switch certificates deletes that installation's local settings,
layouts and remembered controllers. Export any needed layouts before replacing
the app. Open a short touch window and select the board in the new app.
If the board still remembers another phone, follow the
[Bluetooth ownership reset steps](pairing-without-usb.md#give-the-board-to-a-different-phone).

### Signed Android App Bundle for Google Play

~~~powershell
flutter build appbundle --release
jarsigner -keystore $keyStore -signedjar build/signed/pinlink-release.aab build/app/outputs/bundle/release/app-release.aab pinlink
jarsigner -verify build/signed/pinlink-release.aab
~~~

Use the signed `.aab` for Play distribution. For each update, advance the
version number in `app/pubspec.yaml` or supply `--build-name` and
`--build-number` to the release build. Leave dependency resolution enabled for
release builds so Flutter regenerates release plugin registration after debug
and integration-test builds. For Unix shells, use the same
`zipalign` and `apksigner` binaries from the SDK build-tools directory without
the Windows executable extensions. See the
[Android command-line build and signing reference](https://developer.android.com/build/building-cmdline)
and the [Flutter Android release guide](https://docs.flutter.dev/deployment/android).

## Reproduce the network candidate on Windows

Use firmware/sdkconfig.defaults for a clean build. If reusing a generated sdkconfig.esp32 from a prior build, reconcile it with the checked-in defaults first. CONFIG_MBEDTLS_HAVE_TIME_DATE and the CA bundle must be enabled, and CONFIG_ESP_TLS_INSECURE must remain disabled. The compiler checks these settings.

From the repository root with the preceding SDK setup and a populated Flutter package cache, run the following. The staging script removes the debug instrumentation dependency in a temporary directory. The installed Android identity is dev.pinlink.phaseonecheck. Keep the installed signing key to update in place. Never uninstall the current controller app as a workaround for a signing mismatch.

~~~powershell
pio run -d firmware
python scripts/check-phase1.py
Push-Location app
flutter pub get
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub
flutter test --no-pub -r expanded
Pop-Location
python scripts/build-android-companion.py
$bt = "$env:ANDROID_HOME\build-tools\36.0.0"
$dir = "artifacts\android-companion"
& "$bt\zipalign.exe" -P 16 -f 4 "$dir\pinlink-unsigned.apk" "$dir\aligned.apk"
& "$bt\apksigner.bat" sign --ks $keyStore --out "$dir\pinlink-local.apk" "$dir\aligned.apk"
& "$bt\apksigner.bat" verify --print-certs "$dir\pinlink-local.apk"
adb -s YOUR_DEVICE_ID install -r "$dir\pinlink-local.apk"
~~~

The locally installed release-mode APK uses the existing development signing identity for compatibility. A store release requires controlled signing. Use scripts/firmware-host.sh on Linux with the PlatformIO SDK installed. On Windows the equivalent test uses Zig 0.15.2.

~~~powershell
$j = "$env:PLATFORMIO_CORE_DIR\packages\framework-espidf\components\json\cJSON"
zig cc -std=c11 -Wall -Wextra -Werror -Ifirmware/main -Ifirmware/test/fakes "-I$j" firmware/main/core.c firmware/main/automation.c firmware/main/wire.c firmware/main/config.c firmware/test/host.c "$j\cJSON.c" -o "$env:TEMP\pinlink-host.exe"
& "$env:TEMP\pinlink-host.exe"
~~~

Only on a matching PinLink board after backing up the running application, checking board identity and comparing the actual 0x8000 partition table with partitions.bin, use the existing esptool 4.11 installation for an application-only update. The 2 MiB factory slot starts at 0x20000. Preserve NVS and bootloader.

~~~powershell
python -m esptool --chip esp32 --port COM3 --baud 460800 write_flash --flash_size keep 0x20000 firmware/.pio/build/esp32/firmware.bin
~~~

If serial auto-reset is unreliable, verify boot mode first. Use --before no_reset only if already in DOWNLOAD_BOOT. GPIO27 controls enrollment in the release. The release has no diagnostic command parser. ROM and SDK startup logs can remain visible.
