# PinLink ESP32 and Android connection log

This records earlier hardware sessions, including the former manual-key flow.
For the current pairing and reset steps, see [Pair without USB](pairing-without-usb.md).

## Background reconnect test

1. Install PinLink, pair the board, and turn on **Settings → Background
   reconnect**. Run `adb shell dumpsys activity services dev.pinlink.phaseonecheck`
   and check that the PinLink connection service is in the foreground.
2. Use the isolated serial fixture below. With the ESP32 idle, send
   `adb shell input keyevent KEYCODE_SLEEP` and check
   `adb shell dumpsys power` for an asleep or dozing state.
3. Send `TEST PAIR` on COM3. Record the time until `READY` and confirm the
   phone stayed asleep.
4. Repeat after removing PinLink from Android's recent apps. On the test
   phone, `adb shell cmd activity stack list` identified the root task that
   contained only PinLink. The shell's `cmd activity stack remove` removed
   that task while the service stayed active. Reboot the fixture with its
   serial reset before opening the next pairing window.
5. Compare the saved revision and configuration hash after both runs and
   restore production firmware.

On December 13, 2026, PinLink reached READY in 1.3 seconds with the Android
16 phone asleep. It reached READY in 6.0 seconds with PinLink removed from
recent apps and the phone still asleep. Both runs used the serial trigger
and the existing Android bond.

## Recovery after Android forgets the bond

The ESP32 can still hold its side of the bond after Android forgets it.
On December 13, 2026, ADB showed the phone had no bond for PinLink-ac83.
With the earlier firmware, a fresh scan saw the board, then the encrypted
connection timed out. The repaired fixture allowed the same Android identity
to renew its bond in the explicitly opened pairing window.

To reproduce with the current serial fixture, first remove only the target
controller from Android's saved Bluetooth devices. Build and flash the fixture
as shown below. Open its pairing window by sending `TEST PAIR` over serial,
then reconnect or select the scanned board in PinLink and accept the system
pairing prompt. Confirm `READY` on serial and verified sync in the app.
Record `TEST SNAPSHOT` before and after pairing. Confirm that the same pins
and rules appear on Android. Restart the app after disconnecting, open another
pairing window, and confirm automatic reconnect. Restore production afterward.

## Current keyless Android test

The installed production app and firmware use touch-triggered, keyless pairing
as described in the [pairing guide](pairing-without-usb.md). The following
procedure reproduces the December 13, 2026 hands-off test with an already bonded
Android phone, an unloaded ESP32 and an authorized ADB connection. Use the same
partition map as the production firmware.

1. Run `adb devices -l` and `python -m serial.tools.list_ports`. Record the Android
   serial and ESP32 port. Build production from source and retain its
   `firmware.bin` for restoration.
2. Build the isolated fixture and flash its application partition.

   ~~~powershell
   python scripts/serial-gpio-test.py --prepare .tooling/serial-phone-rules --phone-rules
   pio run -d .tooling/serial-phone-rules -e esp32
   python -m esptool --chip esp32 --port COM3 --baud 460800 write_flash --flash_size 4MB 0x20000 .tooling/serial-phone-rules/.pio/build/esp32/firmware.bin
   ~~~

3. Run the following command with your phone's ADB serial. The runner records the
   saved revision and hash, sends `TEST PAIR` over COM3, and starts PinLink through
   ADB. It waits for automatic reconnect, disables Android Bluetooth, then verifies
   the safe LOW baseline, offline HIGH pulse and LOW restoration. It re-enables
   Bluetooth and checks automatic reconnect again. It restores the initial
   Bluetooth state and stops PinLink when it exits.

   ~~~powershell
   python scripts/serial-phone-rules-test.py --port COM3 --android ANDROID_SERIAL
   ~~~

4. Restore and verify the production firmware after every run.

   ~~~powershell
   python -m esptool --chip esp32 --port COM3 --baud 460800 write_flash --flash_size 4MB 0x20000 firmware/.pio/build/esp32/firmware.bin
   python scripts/serial-gpio-test.py --port COM3 --status-only
   ~~~

On the test board, the fixture selected GPIO18. COM3 read LOW before connection,
HIGH after verified Android reconnect, and LOW → HIGH → LOW with Android
Bluetooth off. It read HIGH again after automatic reconnect. Saved revision 3 and
its configuration hash matched before and after. After restoring production,
COM3 reported `IDLE` and ignored `TEST PAIR`.

## Historical setup before keyless pairing

- ESP32-D0WD-V3 on Windows COM3 at 115200 baud for serial diagnostics.
- M2101K6P phone running Android 16, with USB debugging authorized and PinLink installed.
- The board is already provisioned over USB. The pairing key stays out of this file and command output.
- Board name `PinLink-ac83`. The app must display **verified and synchronized** and serial must reach `READY` to pass.

## Historical connection procedure

1. Connect the ESP32 and phone over USB. Check the phone with `adb devices -l` and the board with `python -m serial.tools.list_ports`.
2. Run `python scripts/serial-gpio-test.py --port COM3 --status-only` or send `STATUS` at 115200 baud. Confirm `PinLink-ac83 IDLE`. Close any other COM3 monitor before flashing.
3. Enable Bluetooth on Android. Open **PinLink → Devices**. Allow **Nearby devices** if Android asks. If Android is retaining the incomplete bond from a failed test, open the Bluetooth details for **PinLink-ac83** and forget that device.
4. Hold the GPIO27 touch electrode for about two seconds and release. Serial should report `PAIRING_ADVERTISING`. Tap **Scan nearby** and select **PinLink-ac83** with the **Supported** label within the 60-second window.
5. Enter the existing provisioning key in PinLink. Confirm Android's pairing prompt if it names **PinLink-ac83**.
6. PinLink discovers the service, reads its encrypted identity, authenticates, and fetches the board capabilities and configuration. Check the app and serial for the success messages above. If pairing fails, capture the Android Bluetooth event and the matching serial state or disconnect code.

## Attempts and findings

| Step | Observed result |
| --- | --- |
| USB provisioning and GPIO27 touch | The board saved the key. The phone repeatedly detected the expected board after a touch. |
| Android GATT cache recovery | Android initially returned the previous firmware's GATT services. A per-device cache recovery and a separate stored radio address allowed discovery of the PinLink service in later attempts. |
| Bonding and encrypted identity | Android sometimes recorded a bond. The ESP32 still lost the link before the encrypted identity or PinLink authentication finished. Android HCI reason `0x08` matched the ESP32's NimBLE reason `520`. A subsequent retry of a partially saved bond returned Android HCI `0x06` (key missing). |

## Historical GPIO test sequence

1. Prepare a separate project with `python scripts/serial-gpio-test.py --prepare .tooling/serial-gpio` and build with `pio run -d .tooling/serial-gpio`.
2. With the ESP32 bare, flash the fixture with `python -m esptool --chip esp32 --port COM3 --baud 460800 --after no_reset write_flash --flash_size 4MB 0x20000 .tooling/serial-gpio/.pio/build/esp32/firmware.bin`. The fixture reloads the existing revision 1 rule from NVS.
3. Stop the PinLink app and turn off Android Bluetooth. Run `python scripts/serial-gpio-test.py --port COM3`. The runner sends `TEST READ`, `TEST HIGH`, and `TEST LOW` over USB and checks GPIO19 input, GPIO23 hardware readback, rule history, and BLE IDLE. Each GPIO19 change comes from switching its internal weak pulls.
4. Restore phone Bluetooth. Retry the Android steps above using a fresh touch window. The diagnostic build tests NimBLE with host flow control disabled to see whether it affects the controller link timeout. This hypothesis comes from an ESP32 report under sustained notifications, a different workload from pairing. [Espressif issue 18926](https://github.com/espressif/esp-idf/issues/18926).
5. Restore production with `python -m esptool --chip esp32 --port COM3 --baud 460800 write_flash --flash_size 4MB 0x20000 artifacts/esp32/firmware.bin`. Confirm the hash verification and check `STATUS` again.

For a manual serial run, open COM3 at 115200 baud and send each command with a newline. Start with `TEST READ`, then alternate `TEST HIGH` and `TEST LOW`, waiting for each report before sending the next command. The expected `pad23` values are 0, 1, 0, 1, 0. The fixture's `TEST` commands exist only in the separate diagnostic build.

## Serial test result

2026-12-10. The diagnostic loaded revision 1 and COM3 reported `IDLE`. Android Bluetooth was off and the app was stopped. The runner sent the following commands and enforced each expected result.

| USB command | Debounced GPIO19 | GPIO23 pad | Rule history sequence |
| --- | --- | --- | --- |
| `TEST READ` | LOW | LOW | 0 |
| `TEST HIGH` | HIGH | HIGH | 2 |
| `TEST LOW` | LOW | LOW | 4 |
| `TEST HIGH` | HIGH | HIGH | 6 |
| `TEST LOW` | LOW | LOW | 8 |
| `TEST HIGH 23` | — | — | Rejected as an unknown command |
| `TEST READ` | LOW | LOW | 8 |

Each valid response reported `offline=1`. The hardware readback came from GPIO23's digital input buffer. The external LED and switch acceptance remains pending.

## December 10 Android attempt

2026-12-10. I removed the stale PinLink-ac83 Android bond, then opened a new touch window after the serial test. The phone found the board at −59 dBm. With NimBLE host flow control disabled, COM3 advanced to `AUTHENTICATING` and Android recorded `BOND_BONDED`. The app reported GATT 137 (`GATT_AUTH_FAIL`) on its encrypted identity read and closed the link. The ESP32 recorded reason 531 (`0x213`) after the app disconnected.

The next build keeps this radio setting and retries the encrypted identity read on the same Android connection for a bounded window when Android returns a GATT authentication error. The application challenge and snapshot sync still have to pass.

## Hands-off pairing test

2026-12-12. The operator requested that the board and phone be operated entirely over USB. The temporary fixture accepts `TEST PAIR` on COM3 while the provisioned ESP32 is idle. This opens the same 60-second advertisement window used by GPIO27. The test uses ADB to launch PinLink, select the peripheral and handle the Android dialog. Secret entry uses the saved local credential. The production image does not implement this serial command.

The first hands-off retry opened the window and detected PinLink-ac83 at −73 dBm. The saved bond brought COM3 to `AUTHENTICATING`. Android again returned GATT 137 on the encrypted identity read, and COM3 reported reason 531 when the app disconnected.

The pinned ESP-IDF source confirms that NimBLE's `sm_sc_only` setting applies Security Mode 1 Level 4 to every protected ATT characteristic. Level 4 requires link-layer MITM authentication, which the board's Just Works pairing cannot provide. The firmware now uses encrypted ATT access, compiles legacy pairing out, checks the stored Secure Connections bond and 128-bit key size, and still requires the PinLink challenge. The next retry verifies that policy on the physical phone.

The corrected fixture passed the hands-off connection test. Esptool verified the flash, `TEST PAIR` opened the advertisement window, and the phone detected PinLink-ac83 at −75 dBm. COM3 reached `READY`. The application displayed **PinLink-ac83 is verified and synchronized** and listed the remembered controller as connected. This confirms that the Android session completed the encrypted identity read, device proof, owner enrollment and configuration sync.

## Reconnect and offline rule verification

1. I used ADB to stop PinLink and turn Bluetooth off. The serial runner reset the ESP32 and confirmed that it loaded revision 1. Two `TEST HIGH` / `TEST LOW` cycles changed GPIO23 to HIGH and LOW through the saved rule while BLE stayed idle.
2. I restored phone Bluetooth, opened the fixture's window with `TEST PAIR`, then used ADB to select **Reconnect** on the remembered controller. COM3 reported `AUTHENTICATING` then `READY`. Android showed **verified and synchronized** without requesting the key again.
3. I opened **Automation** and refreshed **Execution history**. The Android screen showed GPIO23 applied at both HIGH and LOW, with matching GPIO19 input values. Those events occurred while Android Bluetooth was off.
4. I reflashed and verified the production image, then sent `TEST PAIR` on COM3. The board remained `IDLE`, confirming the test trigger is absent from production. The corrected production firmware and matching Android APK are in `artifacts/`.
