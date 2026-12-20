# PinLink progress tracker

Status: Firmware and app implemented. ESP32 and Android builds, firmware host tests, Flutter tests, and Android emulator integration passed. Secure Android sync, reconnect, both Android connection rules, and the serial-driven offline GPIO rule passed on physical hardware. External circuit acceptance remains open.

## Milestones
- [x] M0 Repository scaffold, architecture, protocol contract
- [x] M1 GPIO engine and persistent configuration implementation
- [x] M2 BLE transport, enrollment and authentication implementation
- [x] M3 Flutter discovery, connection and synchronization implementation
- [x] M4 Pin configuration and dashboard editor implementation
- [ ] M4A Autonomous rule engine, visual editor, synchronization, and history implemented and tested in simulation. Physical acceptance pending.
- [x] M5 Reconnection, conflict resolution and recovery, verified with simulated transport and fake NVS
- [x] M6 Automated tests, builds, CI workflow and documentation
- [ ] Physical ESP32 and phone acceptance tests

## Current session
- Date: 2026-12-13
- Active milestone: Physical M4A and system acceptance
- Exact next action: When hands-on testing resumes, check the physical GPIO27 short touch and advertising timeout on production. Use a spare configuration for destructive reset, a second phone for unauthorized-owner rejection and external parts for GPIO19/GPIO23 and GPIO34 acceptance.

## Detailed task log
| Task | Status | Files | Evidence / test result | Next action |
|---|---|---|---|---|
| Workspace inspection | Done | AGENTS.md, PROGRESS.md | Both read in full. No existing source or Git repository. | Build the initial vertical slice |
| Scaffold | Done | firmware/, protocol/, docs/, scripts/, .github/workflows/ | JSON fixtures and CI YAML parsed | Check hardware results when available |
| GPIO and autonomous rules | Implemented, physical validation pending | firmware/main/core.*, automation.*, config.*, device.*, firmware/test/ | Host suite passed. ESP32 target linked and produced binaries. | Run hardware checklist |
| BLE protocol and Flutter workflow | Implemented, physical validation pending | firmware/main/ble.c, wire.*, app/lib/, app/test/, app/integration_test/ | Clean analyzer, 15 host tests, signed APK, and two Android emulator integration cases passed | Test actual BLE enrollment and GPIO with a phone and board |

## Decisions and deviations
- ESP32 platform pinned to Espressif32 6.13.0 / ESP-IDF 5.5.3 and the DOIT DevKit V1 target.
- Use flutter_reactive_ble 5.4.2 with its verified BSD license for Android and iOS. FlutterBluePlus currently requires a commercial license for for-profit use.
- Authenticate each application message with a session-derived HMAC in addition to encrypted LE Secure Connections GATT. First enrollment can still be relayed. See the threat model.
- Combined THEN and ELSE actions occupy eight slots per rule. Compact rule storage fixed the original ESP32 static DRAM link overflow. Digital I/O, PWM, sampling, and offline rules share the same dispatch task.

## Build and test evidence

- Initialized Git on `main` for a source-only GitHub push. Local toolchains, editor settings and compiled artifacts stay out of Git. The CI workflow builds uploadable firmware and Android artifacts from source.
- 2026-12-13. Added the firmware and Flutter Bluetooth actions `bleReconnect` and `bleDisconnect` for input rules. Reconnect opens a bounded window for the enrolled owner and requires offline rule execution. Disconnect stops advertising and suppresses the usual automatic reconnect for that disconnect. Firmware host tests passed for an analog crossing, a digital edge, Bluetooth action priority, and action encoding. The PlatformIO production and serial fixture builds passed. All 21 Flutter tests passed, including both action picker options and serialization. Dart analysis and protocol JSON parsing passed. The debug and release APKs both built. Verified the Android adaptive and five legacy icons in the signed debug APK, and all 19 iOS icon sizes in the catalog. Installed the debug APK in place on Android. The iOS build was not run.
- 2026-12-13. Added the opt-in Android Background reconnect setting. A connected-device foreground service shares the Flutter engine with the activity, waits for the last remembered board using Android GATT auto-connect, and runs the normal authenticated configuration sync. Added a notification stop action and service restart support. Both Android debug and release APK builds succeeded. The debug APK installed in place with the existing certificate. Dart formatting and analysis passed. All 19 Flutter tests passed, including the simulated test for authentication and cancellation with no foreground activity.
- 2026-12-13. Follow-up for the rule builder GPIO lists. WHEN, cancellation guards, THEN and ELSE now offer compatible unconfigured pins from the board manifest. Selecting one stages its mode and the rule in the same draft. Existing pin modes stay exclusive, and new outputs use the saved safe-state default. An offline rule requires an explicit opt-in for each new autonomous output. Flutter analysis and all 18 tests passed. The new widget regression selected GPIO18 as input and GPIO21 as output, checked that the draft was saved locally, and applied the rule and both modes together to the simulated controller. The Android debug APK built, matched the existing signing certificate, and installed in place on the physical phone. ESP32 firmware stayed at the previously verified build.
- 2026-12-13. Follow-up for lost Android bond. Android's Bluetooth diagnostics showed PinLink-ac83 had no LE key, and the app had no remembered entry. The pinned NimBLE stack asks the application whether it should replace a stale bond. Added a handler in `firmware/main/ble.c` that can replace only the existing owner's bond in a live touch window and only for a new bonded 128-bit Secure Connections session. The owner is supplied from the existing NVS identity record in `firmware/main/device.c`. Builds for production and the isolated serial fixture passed, as did the native firmware host suite with simulated GPIO, clock and NVS. Android app source and APK were unchanged for this firmware repair. Updated the pairing guide, threat model and serial test instructions.
- 2026-12-13. Removed a stale USB-key instruction from Android authorization errors and the release guide. Dart format reported zero changes, Dart analysis reported no issues, and all 17 Flutter host tests passed. Both Android 36 emulator integration tests passed with simulated BLE and native SQLite/Keystore. The PlatformIO production rebuild passed and matched the SHA-256 of the flashed image. The Android debug APK, release APK and release AAB rebuilt successfully. APK alignment and signature verification passed. The AAB signature verified with the expected trust warnings for the disposable self-signed test certificate. Production distribution still requires the release owner's key. Verified 16 local documentation links and anchors.
- 2026-12-13. The checked-in `scripts/serial-phone-rules-test.py` runner repeated the physical result and exited 0. Its procedure and COM3/ADB commands are linked from README in `docs/android-connection-log.md`. Native Zig C11 tests with `-Wall -Wextra -Werror` passed, including a simulated factory configuration reset that discarded the old pins, changed the epoch, rejected a stale edit and reloaded defaults. Zig's compiler cache writes failed inside the Windows sandbox. The same compile and test passed outside it using the existing workspace cache.
- 2026-12-12. The latest product request replaces USB key entry with encrypted BLE enrollment in the touch window, adds Bluetooth-only reset on a long hold, and moves factory reset to the owner app. Added Android connection rule conditions and compatible unconfigured widget pins. The native host suite passed the connection/disconnect rule regression. Updated both README-linked guides for the new behavior.
- 2026-12-07. Native Zig C11 compile with -Wall -Wextra -Werror and firmware/test/host.c, followed by .tooling/firmware-host.exe, exit 0. Simulated GPIO, timers, NVS, parser and snapshot recovery passed.
- 2026-12-07. pio run -d firmware, exit 0 after compacting static storage. Original ESP32 target reported 124,560 bytes static RAM and 615,453 bytes flash at this checkpoint. Final source rebuild is in progress.
- 2026-12-07. In app/, dart format lib test integration_test, flutter analyze --no-pub, flutter test --no-pub, exit 0. Analyzer found no issues. Eleven codec, widget and simulated BLE integration tests passed at this checkpoint.
- 2026-12-07. adb devices -l, exit 0 after starting ADB outside the sandbox. No Android phone attached. Android debug build and emulator setup are in progress.
- 2026-12-07. ESP32 final checkpoint before the additional divider and allocation checks. pio run -d firmware, exit 0; 124,568 bytes static RAM and 616,541 bytes program flash. Images available in artifacts/esp32. Flutter analysis and 12 tests passed, including the independent HMAC vector.
- 2026-12-08. Rechecked COM and Android USB access. No serial ports or Android devices reported. Resumed flutter build apk --debug --no-pub and the interrupted API 36 system-image download. Added APB PWM divider validation in the app and firmware, allocation failure detection before canonical config commits, and a C host test for request ID deduplication.
- 2026-12-08. Native C host runner exit 0. Incremental pio run -d firmware exit 0, 124,568 bytes static RAM and 616,797 bytes flash. Verified and copied the ESP32 artifacts. The ESP-IDF 5.5.3 legacy touch driver emits a deprecation warning.
- 2026-12-08. flutter analyze --no-pub and flutter test --no-pub both exit 0. Fourteen host tests passed at this checkpoint, including the stale dashboard and PWM validation.
- 2026-12-08. The Android 36 emulator archive matched the official SHA-1. ADB identified emulator-5568 and reported sys.boot_completed=1. The emulator is for Android plugin and application checks. It supplies no physical BLE or GPIO evidence.
- 2026-12-08. dart format lib test integration_test, dart analyze, and flutter test --no-pub --reporter expanded exited 0 after adding the MTU 23 ATT-write timeout regression. All 15 Flutter host tests passed.
- 2026-12-08. flutter build apk --debug --no-pub exited 0 on final app source. apksigner verify --verbose passed with APK Signature Scheme v2. aapt reported package dev.pinlink.pinlink, version 1.0.0, minimum SDK 24, target SDK 36, and arm64-v8a, armeabi-v7a, and x86_64. ADB installed and cold-launched the app on the emulator.
- 2026-12-08. flutter test integration_test -d emulator-5568 --no-pub --reporter expanded exited 0. Two Android emulator tests passed. The controller test used a simulated MTU 23 peripheral. The storage test exercised native Android SQLite and the Android Keystore-backed secure storage plugin.

## Delivered artifact checksums

| Artifact | SHA-256 |
|---|---|
| artifacts/android/pinlink-debug.apk | 2011ea7f2756a5368c5d3225cd1015dc2fa84ed1ed2d94a2e43ba79b82891e7c |
| artifacts/esp32/firmware.bin | 83924176155ee38068bae10a98fb60baa0791b34081494e5669996882f15cbd8 |
| artifacts/esp32/bootloader.bin | 3c0b59aa4df10594cdc7d2cdf3edcb8c499d2a3ed540902d38b280677f3893ab |
| artifacts/esp32/partitions.bin | 512b9a10124c112dc54e07770352181f97fd940a810535e8e6ea82d3c74b9ae1 |

## Physical acceptance session

- 2026-12-13. Verified rule-driven Bluetooth on the bare ESP32 and authorized Android phone. The isolated serial fixture added a temporary RAM-only rule using the weak pulls of an unused GPIO21 input. HIGH opened a reconnect window while Android Bluetooth was off. After Bluetooth was enabled, ADB and COM3 recorded READY. LOW disconnected the session and kept advertising off even with automatic reconnect enabled in the fixture. The next HIGH led to READY again. The saved NVS snapshot remained at revision 3 with SHA-256 `4a52ab35f4249015328886d4c8001493b469b14da107d5c5faaf1cae14582892`. Installed the 618,848-byte production application at 0x20000. Esptool verified the image, and COM3 reported IDLE and ignored the serial pairing test command. Analog threshold crossing was verified with simulated samples in the firmware host suite.
- 2026-12-13. Installed and enabled Background reconnect on the M2101K6P Android 16 phone. ADB confirmed the connected-device service was foreground. With Android asleep, COM3 opened the fixture's pairing window and the ESP32 reached authenticated READY in 1.3 seconds. Removed only the PinLink activity task, verified that Android had no PinLink activity, and repeated the test while asleep after resetting the ESP32. The ESP32 reached READY in 6.0 seconds. Android SQLite and the board agreed on revision 3, configuration hash `4a52ab35f4249015328886d4c8001493b469b14da107d5c5faaf1cae14582892`, GPIO19 input, GPIO23 output, and the enabled Button controls LED rule. Restored the 617,744-byte production image with esptool hash verification. COM3 reported IDLE and ignored the fixture-only command. A phone reboot was not part of this physical test.
- 2026-12-13. Verified the updated rule builder through ADB on the physical phone with production PinLink-ac83 reporting READY over COM3. WHEN offered GPIO18 as a new digital input and excluded GPIO23, which was already configured as an output. THEN offered GPIO18 as a new digital output and excluded input-only GPIO34. Exited the editor without saving or applying a draft. The Flutter regression covers application through the simulated controller.
- 2026-12-13. Reproduced the reported Android-forget failure with the previous firmware's serial fixture and the final installed app. ADB showed no Android bond for PinLink-ac83. A fresh scan saw the board at −56 dBm. COM3 stayed in CONNECTING until Android timed out and the link closed before authentication. With the repaired fixture, COM3 reported that it replaced the existing owner's stale bond. ADB accepted Android's system pairing prompt, COM3 reached READY, and PinLink showed verified and synchronized without a key. The app received GPIO19 as input, GPIO23 as output, and enabled rule 1, Button controls LED. The app database and ESP32 reported the same unchanged revision 3 and configuration SHA-256 `4a52ab35f4249015328886d4c8001493b469b14da107d5c5faaf1cae14582892`.
- 2026-12-13. After the new bond, force-stopped PinLink, disabled Android Bluetooth and observed DISCONNECTED. COM3 opened a new test window. After ADB re-enabled Bluetooth and cold-launched PinLink, COM3 reached AUTHENTICATING then READY without a pairing action or key. UI Automator confirmed verified synchronization after the app finished fetching data. The on-phone SQLite snapshot again matched revision 3, the same hash, and the same two pins and enabled rule. Flashed the repaired 617,744-byte production firmware at 0x20000, verified the write with esptool and observed IDLE. Production ignored the test-only serial pairing command. A physical GPIO27 touch was outside this hands-off test.
- 2026-12-13. Used COM3 and ADB to run temporary connect and disconnect rules on the bare ESP32 with the physical, previously bonded M2101K6P Android 16 phone. The foreground app automatically reconnected after the serial trigger. GPIO18 pad readback went from LOW to HIGH on the authenticated connection. With Android Bluetooth disabled, GPIO18 went LOW, pulsed HIGH, and returned LOW. After Bluetooth resumed the app automatically reconnected again, and GPIO18 returned HIGH. The board's history advanced to 2, 4 and 6 across the completed actions. The NVS configuration remained at revision 3 with SHA-256 `4a52ab35f4249015328886d4c8001493b469b14da107d5c5faaf1cae14582892`. The temporary rules used RAM only, and pad values came from the ESP32's digital input buffer. Esptool verified the restored 617,040-byte production application at 0x20000. COM3 reported IDLE and did not accept the fixture's serial pairing trigger. The phone's original Bluetooth state was restored.
- 2026-12-13. Final debug APK build and APK Signature Scheme v2 verification passed. Android rejected the first update because the emulator build used a different debug certificate. Re-signed with the existing phone build's certificate, verified the match, and installed successfully using `adb install -r`. ADB cold-launched PinLink and UI Automator confirmed the remembered PinLink-ac83 entry remained in Devices. No application data was cleared.
- 2026-12-12. Using the isolated serial-triggered fixture and ADB, the installed Android app reached READY with the existing BLE bond and no provisioning key. Then exercised the Bluetooth-only reset path. The ESP32 reopened a pairing window and reported the same revision 3 and configuration hash before and after reset. Android accepted a new system bond and synced without key entry. The Automation screen still showed the saved GPIO19-to-GPIO23 rule. The automated attempt that first missed Android's system pairing confirmation was repeated with the confirmation handled.
- 2026-12-12. Restored and verified the updated production image at 0x20000. COM3 reported IDLE and ignored the test-only serial trigger. Installed the final signed debug APK. Flutter analysis, all 17 Flutter tests and the native firmware host suite passed. Built the release APK and AAB from source, verified APK alignment and signing, and verified the AAB signature using a disposable test certificate. The guides and README links were checked. The factory-reset app flow passed a simulated regression test. No physical factory reset was run on the user's saved configuration.

- 2026-12-12. Added GPIO4, GPIO13 and GPIO14 as digital I/O and PWM. GPIO16/17 have a separate build-time opt-in for verified boards. Added a two-second authenticated GPIO2 LED diagnostic without admitting GPIO2 to general configuration. Refreshed the Material 3 connection screen, controls, pin filters and automation overview. Building both targets and checking the attached hardware.
- 2026-12-12. PlatformIO built the production and serial-enabled test images. The native host suite passed capability checks for the new GPIOs, restricted pull/output modes and GPIO2 reservation. Flutter analysis and all 15 Flutter tests passed with the revised interface. The protocol schema parses successfully.
- 2026-12-12. The authorized Android phone reconnected to the updated ESP32 fixture and displayed 16 configurable pins. Triggered the onboard LED test from the real Pins screen. COM3 observed GPIO2 with output disabled, then output enabled at digital HIGH for approximately 2000 ms, then input/output disabled. This is electrical pad evidence. The LED’s emitted light was outside the scope of the instrumented observation. Inspected the dark Pins screen on the phone and reflashed the 616,752-byte production image with hash verification. COM3 returned to IDLE and the test-only serial pairing trigger left it IDLE.
- 2026-12-12. The user confirmed the onboard light worked, supplying visual evidence for the same GPIO2 test. The final Android build finished, installed over ADB, cold-launched and displayed the new System, Light and Dark theme controls. Final Flutter analysis and all 15 Flutter tests passed. APK Signature Scheme v2 and delivered firmware/APK checksums were verified.

- 2026-12-08. Windows and pySerial detected a Silicon Labs CP210x USB-to-UART bridge on COM3. ADB reported a physical M2101K6P phone in the authorized `device` state. These observations confirm the USB connections. ESP32 silicon identification and flashing await confirmation that GPIO loads are disconnected.
- 2026-12-08. Recomputed all four delivered artifact SHA-256 checksums. They match the values above.
- Physical flash. User confirmed GPIO loads were disconnected. `esptool.py --chip esp32 --port COM3 --baud 115200 flash_id` identified ESP32-D0WD-V3 silicon revision v3.1, 4 MB flash and ADC VRef eFuse. `write_flash --flash_size 4MB` at 460800 baud completed with hash verification at 0x1000, 0x8000, and 0x20000. Reset via RTS completed. No full flash erase was requested.
- Phone installation. ADB reported M2101K6P, Android 16/API 36. `adb install -r` succeeded for the delivered APK. `am start -W` reported a successful cold launch and UI Automator observed the PinLink Devices screen.
- Touch-gated USB provisioning passed. Serial STATUS reported IDLE before the touch. Following the user's hold and release on GPIO27, COM3 reported that the USB provisioning window opened and that provisioning was saved. The random key is protected with Windows DPAPI for the active test, and the key value was excluded from the evidence.
- Touch-triggered BLE discovery passed. During the second physical touch window the board reported PAIRING_ADVERTISING over COM3. The phone's Devices screen showed PinLink-ac83 as Supported at −80 dBm. This observation establishes radio discovery. Authenticated enrollment is a separate check.
- 2026-12-10. COM3 and the authorized Android phone were both still attached. The app reported “The PinLink GATT service is incomplete” after the last physical connection attempt. Added specific GATT discovery diagnostics to distinguish a missing service from missing characteristic properties. The offline GPIO rule remains unconfigured.
- 2026-12-10. Captured IDLE before the next GPIO27 touch, then PAIRING_ADVERTISING and a fresh Android scan result at −71 dBm. GATT discovery returned GAP, GATT, and an older custom service `4fafc201-1fb5-459e-8fcc-c5c9c331914b`, while the current board advertised the PinLink protocol. Added one Android per-device GATT cache refresh and fresh connection on layout mismatch. Authentication remains required after rediscovery.
- 2026-12-10. The app cache-recovery build passed Dart analysis and all 15 Flutter host tests. On Android 16 the retry still returned the old custom service at −61 dBm. The firmware now creates a separate random static BLE address in NVS to keep the radio cache independent of the chip's factory address. Its authenticated device ID and USB provisioning key remain unchanged during the firmware update.
- 2026-12-10. Firmware host tests and PlatformIO build passed for the new radio address. After the user confirmed loads were removed, flashed only the factory app at 0x20000. Esptool verified the write. COM3 reported the same PinLink name and BOOT followed by IDLE. Android initially targeted the old address again. Restarted Bluetooth, confirmed it was enabled, and began a fresh scan while COM3 showed PAIRING_ADVERTISING.
- 2026-12-10. The restarted phone found the controller at −56 dBm and reached GATT discovery, which the BLE plugin rejected with “Bonding is in progress.” The app now waits up to 25 seconds for Android bonding and retries discovery while keeping the same connection. Encrypted identity read and application authentication still gate configuration.
- 2026-12-10. Flutter analysis and 15 host tests passed with the bonding wait. The Android debug build installed successfully on the physical phone. The app detected the controller at −57 to −58 dBm and confirmed the Android pairing prompt. In two attempts, Android reported link-layer connection timeout (HCI 0x08), and bonding returned to BOND_NONE. During the second attempt, the ESP32 serial log showed the controller no longer had the connection when NimBLE attempted to terminate it. The ESP32 continued running and resumed advertising. Testing the effect of turning off ESP32 BLE modem sleep and adding pairing status diagnostics.
- 2026-12-10. The firmware host suite passed with simulated GPIO, monotonic clock and NVS. PlatformIO built the firmware with modem sleep disabled and numeric link diagnostics enabled (124,568 bytes static RAM and 616,641 bytes program flash). Esptool flashed and verified the 617,040-byte application image at 0x20000. COM3 returned to IDLE. The delivered APK passed APK Signature Scheme v2 verification.
- 2026-12-10. On the firmware with modem sleep disabled, Android reported BOND_BONDING to BOND_BONDED and successful GATT service discovery. The link dropped during MTU negotiation before the encrypted identity read could complete. Android reported HCI 0x08 and the ESP32 reported NimBLE disconnect reason 520 (0x208). The app had not yet completed application authentication. Retrying with the saved Android bond.
- 2026-12-10. Android reconnect failed with the newly saved bond. Its Bluetooth diagnostics reported HCI 0x06 key missing and GATT status 5. This confirms Android had recorded a bond that the ESP32 could not restore. Updated firmware to let the central initiate security on the encrypted identity read, and moved the app's MTU request after that read. Pending build and physical verification.
- 2026-12-10. The encrypted-read-first firmware built (124,568 bytes static RAM and 616,337 bytes program flash) and its 616,736-byte app partition flashed with hash verification. The updated APK built and installed, Flutter analysis reported no issues and all 15 host tests passed. Removed only the incomplete PinLink-ac83 bond from Android for the retry. Android discovered the custom service and reported BOND_BONDED, then the link timed out with HCI 0x08. COM3 confirmed disconnect 520 before application authentication. The encrypted identity read failed. Windows with an Intel Bluetooth adapter separately observed the same ESP32 service advertisement at −61 dBm and reported GATT service Unreachable.
- 2026-12-10. Built an isolated GPIO test fixture under the ignored tooling directory. It commits the GPIO19-to-GPIO23 offline rule only on an empty board through the normal validation and NVS transaction. Restoring production firmware before the LED test keeps the runtime GPIO and reboot test independent of mobile configuration synchronization.
- 2026-12-10. Esptool verified the fixture image and COM3 reported `Physical GPIO19-to-GPIO23 fixture commit result=0 revision=1`. GPIO19 uses digital input with internal pull-down and 30 ms debounce. GPIO23 uses safe LOW and explicitly allows local automation. The rule sets it HIGH while GPIO19 is HIGH and LOW on the falling transition. The rule allows offline operation and leaves startup evaluation disabled. Esptool then verified the byte-identical delivered production image after reflash and COM3 reported IDLE. The phone app was force-stopped and Bluetooth was confirmed off (global state 0, previously 1). Physical LED observation and a wiring power cycle are pending.
- 2026-12-10. The user could not complete the switch/LED wiring and confirmed the parts are no longer available. No physical input transitions, output observations or voltage measurements were taken. Restored phone Bluetooth to its original enabled state (global state 1) and reconfirmed PinLink-ac83 IDLE on COM3. The board retains the test configuration at revision 1.
- 2026-12-10. Confirmed the authorized Android phone and COM3 were still attached. With only these devices available, built an isolated bare-board diagnostic. It restores the existing NVS rule, switches GPIO19's on-chip weak pulls, and enables the GPIO23 input buffer to read the driven pad. It checks startup with the input already HIGH, then two complete HIGH/LOW cycles and matching automation history while the board is offline. The fixture keeps its state on the main task stack after the first link exceeded the ESP32 static DRAM region by 16 bytes. The production sources, provisioning and snapshot are untouched by the fixture.
- 2026-12-10. Bare-board offline diagnostic passed on the actual ESP32. The phone app was stopped and Android Bluetooth was confirmed off before and after the diagnostic. On reset the board restored revision 1, stayed in BLE IDLE, sampled GPIO19 HIGH and reported GPIO23 LOW with zero history entries. An initial release left GPIO23 LOW. In two subsequent cycles, GPIO23 pad readback followed GPIO19 HIGH/LOW and the firmware recorded the corresponding THEN and ELSE action completions. No external switch, LED, or voltage measurement was used. Esptool verified restoration of the delivered production image, COM3 returned to IDLE, and phone Bluetooth was restored to its original enabled state.
- 2026-12-10. The separate serial-controlled fixture passed on COM3. With the phone app stopped and Bluetooth off, the test runner submitted TEST READ, HIGH, LOW, HIGH and LOW. GPIO23 readback was 0, 1, 0, 1, 0; automation history advanced by two per transition and every response confirmed offline operation. TEST HIGH 23 was rejected and a subsequent read was unchanged. The runner and its isolated fixture are in scripts/serial-gpio-test.py and firmware/test/serial_gpio_fixture.inc.
- 2026-12-10. Android's stale PinLink bond was removed. With NimBLE host flow control disabled in the diagnostic build, the phone discovered the device at −59 dBm, Android reported BOND_BONDED, and COM3 advanced to AUTHENTICATING. The app still closed after its protected identity read returned GATT 137. ESP32 reason 531 followed the app disconnect. The first attempt to restore production failed to enter the bootloader. Retrying at 115200 baud wrote and verified the original production image and returned to IDLE. The follow-up app now retries the protected read after Android authentication errors without weakening verification.
- 2026-12-12. The user requested no manual interaction with the ESP32 or phone. A serial test command opens the pairing window only in the isolated fixture. COM3 plus ADB reached AUTHENTICATING with the saved bond at −73 dBm, but the updated Android app still received GATT 137. Reading the pinned ESP-IDF ATT permission check identified an unconditional MITM requirement when the NimBLE SC-only policy is set. The firmware now keeps legacy SMP disabled and checks the stored Secure Connections bond and 128-bit key before allowing encrypted GATT. Retesting on both firmware builds.
- 2026-12-12. The debug APK passed signature verification and installed over USB. Flutter static analysis and 15 host tests passed for the Android identity retry. The firmware host suite passed with simulated GPIO, clock and NVS.
- 2026-12-12. Both PlatformIO builds passed with the corrected policy and legacy SMP disabled. The test image flashed and verified. A serial command opened the window, ADB drove Android enrollment, and COM3 reported READY. The app listed PinLink-ac83 as authenticated and synchronized. This is end-to-end physical BLE evidence obtained using the test image and a serial trigger.
- 2026-12-12. The physical Android Automation screen showed the saved Button controls LED rule as armed with input 19 and output 23. Stopped the app, turned off phone Bluetooth, and reset the ESP32. The fixture reloaded revision 1 and serial drove two HIGH/LOW cycles while BLE reported IDLE. GPIO23 pad readback was 0, 1, 0, 1, 0 and the test confirmed eight execution-history events. Re-enabled Bluetooth, opened the window by serial, and used Android's remembered Reconnect control. No new key entry was requested. COM3 reached READY and Android showed synchronized rule history with GPIO23 = 1 and GPIO23 = 0 and the corresponding GPIO19 values.
- 2026-12-12. Esptool wrote and verified the 616,240-byte production image at 0x20000. The board returned to IDLE. A serial TEST PAIR command did not start advertising on production. Bluetooth was enabled on the phone, and the verified APK and production firmware were copied to artifacts.

## Blockers and risks
- Authenticated Android sync and remembered reconnect passed using the serial-triggered fixture with production BLE security. A new physical GPIO27 touch test on the corrected production image awaits the end of hands-off testing. Unauthorized-phone rejection and a destructive factory reset on a spare configuration remain pending.
- The bare-board offline GPIO check passed using the ESP32's internal pulls and digital pad readback. The external switch/LED test awaits parts. Analog, PWM and interrupted-power acceptance remain pending.
- No macOS or Xcode environment was available for iOS verification. CI YAML parsed locally and the job commands were exercised locally. A hosted CI run is unverified.
- Toolchains initially absent from PATH were installed into .tooling. PlatformIO's Python environment also needed pip. The Android build recovered after restarting Gradle with a single build process and completing its SDK and Maven downloads.

## Resume instructions
Read AGENTS.md and this file. Inspect git status and relevant source. Verify previous results where necessary. Continue first incomplete task; do not redo completed work blindly. Update this file after each milestone and before ending the session.

## Launcher artwork

The built-in imagegen tool generated the master at
`app/assets/branding/pinlink-logo.png`. The app packages Android adaptive and
legacy icons and the iOS launcher icon sizes from this artwork.

~~~text
Use case: logo-brand. Create one production launcher icon for PinLink, a local ESP32 GPIO controller and automation app. Square full-bleed canvas, exact flat dark midnight indigo background (#14182F), all four corners covered. Center a distinctive, simple interlocking circuit-link monogram, with two solid broad rounded geometric paths and a small integrated round terminal at each outer end. The two shapes read as an electrical connection with a subtle forward motion. Use saturated periwinkle (#9CA6FF) and mint teal (#53E2CF) as the only bright colors. Crisp flat vector-like edges, strong silhouette at 24 px, quietly premium industrial design, approximately 55 percent of the canvas width and height with generous equal padding. There must be no text or glyph letters, no outer icon case, no mockup, no lighting, no shadows, no gradients, no added decorative traces, and no transparency. Deliver the icon only.
~~~

## M4A automation checklist
- [x] Rule schema, limits, protocol and dependency validation
- [x] Firmware evaluation, timers, arbitration and safe offline/startup policy implementation
- [x] Atomic persistence and revision synchronization implementation
- [x] Flutter visual rule builder, status, history and manual override implementation
- [x] Firmware host, Flutter host, and Android emulator integration tests
- [x] Bare-board offline GPIO19-to-GPIO23 transitions, persisted rule reload and safe startup with GPIO19 HIGH
- [x] Secure physical Android sync, restart reconnect, and retrieval of offline ESP32 rule history using the serial-triggered fixture
- [x] Physical Android-connected and Android-disconnected rules with GPIO18 pad readback and unchanged revision/hash
- [ ] External switch/LED with phone disconnected, analog threshold and hysteresis, and power cycle with external wiring

# PinLink 2.0 progress extension — two releases

Merge this template into existing PROGRESS.md without replacing historical implementation/test evidence. This is a new upgrade checklist; no task below is pre-marked complete. Prior baseline evidence remains in PROGRESS.md.

Read PINLINK_V2.md for master contract and Phase 1. Read PINLINK_V2_PHASE2.md for Phase 2 only after explicit user approval. Phase 1 has no network implementation. Stop after Phase 1; user separately authorizes Phase 2.

## Current checkpoint
- Active phase: Phase 1 (unless user explicitly authorizes Phase 2)
- Baseline commit / branch: 4713032 main
- Phase 1 release checkpoint: 911f1d5 (local Android release 2.0.0+3, production firmware 87ec67e, timing b39febd)
- Phase 1 automated gate: local checks passed, hosted CI unobserved
- Phase 1 physical acceptance: pending (track separately)
- Phase 2 authorization: not given in this template; record actual user instruction when received
- Phase 2 automated gate / physical acceptance: pending
- Next action: physical acceptance on an authorized ESP32 bench per docs/offline-v2.md

## Phase 1 — offline, modules, time and BLE
- [x] P1.0 Audit current repo, AGENTS/PROGRESS reconciliation, baseline builds/tests, budgets, migration plan.
- [x] P1.1 Driver registry/capabilities, stable IDs, resource allocator, transactional configuration.
- [x] Raw digital/analog/PWM/button/LED/buzzer/MOSFET drivers; relay with active-low and max-on.
- [x] HC-SR04, PIR, servo, DHT11/DHT22, DS18B20, BH1750, BME280 and analog light/soil drivers; safe wiring and fault handling.
- [x] P1.2 Relative timers, auto-off, maximum-on, interval and sequences, cancel/generation/ownership.
- [x] Calendar one-shot/daily/weekly/window, timezone, no catch-up or duplicates, pause/resume.
- [x] Module-property rules, typed comparisons/variables, bounded actions and loop prevention, history and dry-run.
- [x] P1.3 TimeManager monotonic/wall separation, authenticated automatic BLE sync, internal holdover/drift/validity, cold restart and stale clock.
- [x] Optional DS3231 / compatible DS1307 driver and app settings, no RTC requirement; future SNTP interface only.
- [x] P1.4 Flutter dynamic module/pin editors, dashboard real readings/history, controls, timers, visual rules and schedules, Date & Time.
- [x] BLE reset from connected owner app preserving configuration, physical recovery, separate local forget/factory reset, existing background reconnect.
- [x] Atomic config schema/migration, revision/epoch/hash, capabilities and shared C/Dart protocol fixtures; preserve old data.
- [x] P1.5 Firmware target build/host tests, Flutter format/analyze/test/integration, Android build, CI and regression.
- [x] Measured flash/static RAM; runtime heap/stack where board available, budget headroom and known limitations.
- [x] Docs, wiring, clock semantics, threat model, migration/recovery, build/install/flash instructions and artifacts.
- [x] Phase 1 implementation and available automated acceptance gate passed; record release checkpoint and stop.
- [ ] Physical Phase 1 acceptance: relay/LED, ultrasonic, PIR, servo, temp/humidity/analog/I2C, timers without phone/network, BLE sync/holdover, cold boot paused then resumed, pairing reset; RTC-specific tests only if available. Keep individual evidence/pending list.

## Phase 2 — Wi-Fi and Telegram (requires explicit user authorization)
- [ ] User approved Phase 2; verified Phase 1 checkpoint and pending physical limitations.
- [ ] P2.0 Phase 1 regression and measured Wi-Fi/TLS/BLE resource plan.
- [ ] P2.1 BLE Wi-Fi STA provisioning/recovery/secret storage, network status, SNTP source/validity, BLE/RTC fallback.
- [ ] Optional-at-runtime authenticated HTTPS LAN app/browser access with documented trust setup/budget tradeoffs; no WAN listener exposure or external gateway.
- [ ] P2.2 Real ESP-IDF Telegram Bot API long polling, verified TLS, bounded queues/parser, offset/backoff/cancel/reconnect.
- [ ] Dedicated bot token provisioning/test/rotate/revoke, local-confirmed numeric private chat/user enrollment.
- [ ] Fresh session callbacks, backlog discard, replay/dedupe, stale-menu denial and safe output ACK; no offline command replay.
- [ ] P2.3 Per-pin and module independent read/write settings, property/action limits, deny default, composite/indirect authorization, firmware enforcement, revocation.
- [ ] P2.4 Dynamic Telegram menus, real sensor data, timed relay/servo/PWM controls, status/history/read-only rule visibility; Telegram app/Web.
- [ ] P2.5 Configurable notifications: event selection, per-module/pin/rule recipient/template/threshold/cooldown/quiet hours/summary, allowed data only, test send, queue/backoff.
- [ ] P2.6 Flutter Network, Date & Time SNTP, Telegram setup, permissions matrix, notifications editor, open bot/status and reset integration.
- [ ] P2.7 Fake Telegram API, security/permission/indirect/replay tests, SNTP/TLS/reconnect/notification tests and Phase 1 regression; builds, CI, real memory profile where possible.
- [ ] Docs: BotFather setup/chat enrollment, permission matrix examples, alerts, Telegram Web, third-party trust/token recovery, safe networking, measured limits.
- [ ] Phase 2 implementation and available automated acceptance gate passed; artifacts/checksums, outstanding risks.
- [ ] Physical Phase 2 acceptance: original ESP32 + router only; real remote command/read from another network, hidden pin deny, dynamic menu changes, alerts, revoked account, offline local timers, reboot/sync/reconnect, stale action rejection and concurrent BLE. Mark hardware/service-specific gaps pending.

## Log template (copy for each milestone/session)
- Date / active milestone:
- Status (not started / in progress / implemented / automated verified / physical verified / blocked):
- Changed files / commit:
- Architecture decisions and deviations:
- Commands and exact results (exit code / failures / test count; no invented results):
- Flash, static RAM, runtime free heap/largest block, stack and latency measurements or unavailable:
- Security/safety checks and migration compatibility:
- Physical test evidence and pending hardware tests:
- Known limitations / blockers:
- Next concrete action:

Never treat simulated/host tests as physical hardware tests; no fabricated evidence. Keep prior successful results attributed to their correct build. Preserve secrets and user data, do not publish tokens and do not perform destructive operations without permission.
## 2026-12-19 Phase 1 in progress

- Preserved existing modified AGENTS.md and untracked specifications. Merged checklist. Source inventory and targeted review in progress. Retain touch enrollment, encrypted owner commands and existing background behavior.
- Baseline Zig cc with scripts/firmware-host.sh source list and warning flags passed. PlatformIO pio run -d firmware passed with 618437/2097152 flash and 124568 static RAM after retry outside sandbox (compiler detection and cache failures). Dart format --output=none --set-exit-if-changed lib test integration_test clean, dart analyze clean, flutter test --no-pub -r expanded passed 21 after SDK state write retry.
- Partial P1.2 in firmware/main/core.[ch], config.c, device.c, firmware/test/host.c, app/lib/model.dart, pins_page.dart, app/test/codec_test.dart and protocol README/schema. Optional maxOnSeconds shares the existing transaction, canonical omission at zero and dispatcher. No partition change. Existing bounds 14000 config bytes, 32 timers and 32 history records. First link exceeded DRAM by 312 bytes. Packing output state with signed 16-bit values (-1 through 1000) restored baseline static usage. Avoid new static buffers.
- Repeated native tests passed, production build passed 618885 flash, 124568 static RAM. firmware/.pio/build/esp32/firmware.bin SHA256 2D818F638FA7E14CE15FEF9CA878E2450F46C5845F8334FE2A3C1D9B3AE952CD. Formatted changed Dart files, analyzer clean, 22 Flutter tests passed. No serial ports reported. Runtime memory, hardware, Android integration/APK and release gates pending.
- Next finish source audit and budget, compact static staging before adding module descriptors and transactional reservations. Check older client replacement of new fields before release. Other Phase 1 checklist items remain open.

### P1.4 owner transfer and memory
- device.c, core.h, host.c, Flutter controller/settings, simulated BLE tests, protocol schema. Owner reset_bluetooth arms a fresh 1 s touch within 30 s of acceptance, session bound. Lost ACK does not itself transfer ownership. Existing six-second physical recovery remains independent. Simulation scratch is allocated only on request and fails closed on allocation failure.
- Zig native suite, pio run -d firmware (119984 static RAM, 619289 program) and flutter test --no-pub (23) passed. Two analyzer brace infos corrected, recheck with clock changes. Physical pairing and Android service shutdown unverified. Next authenticated time.

### P1.3 internal clock
- clock_state.h, core.h, device/config, host.c, protocol schema, Flutter settings/model/controller and simulated connection tests. BLE probe bounded to 5 s, large corrections require confirmation. Holdover default 24 h. UTC default with four additional POSIX zones. Runtime estimate assumes 200 ppm, not measured. RTC and calendar work pending.
- Host suite passed and production target passed 120184 static RAM, 646933 program. Dart parser ambiguity in new settings corrected after first analysis, rerunning. Next scheduling via shared rule queue.

### P1.2 schedule triggers
- Extended automation/config/core, device and Flutter rule editor/model. Single schedule root, existing guard and action queue. One retained occurrence checkpoint per due local minute. Host suite passed including midnight window, one-cycle dispatch and invalid leap day. Target 120224 static RAM, 649197 program. 25 Flutter tests passed. Analyzer style fixes underway. Cold restart, DST and NVS failure need additional integration evidence. Next single-pin modules.

### P1.1 single-pin profiles
- core/config/device and Flutter pins/model/controls extend GPIO instances in place. Stable ID is the GPIO number. Ten versioned profiles include relay and analog endpoint calibration. Shared dispatcher enforces relay restrictions. Zig host passed, pio run -d firmware 121240 static RAM, 650757 flash. Flutter 26 passed, two style hints. APK build in progress. Next countdown controls. Multi-pin drivers and external circuits outstanding.

### P1.2 manual countdown
- core, device, controls and schema. Safe-zero outputs use bounded restart/extend/ignore, pause HIGH by driving LOW, resume, cancel, timed LOW and generation-safe expiry. Preserve eligible delayed offline sequences on disconnect. Host passed and production built 121560 static RAM and 652333 flash. Dart parse error during overlapping APK build fixed. 26 Flutter tests passed. Retesting Android. Next optional RTC.

### P1.3 optional RTC
- rtc_codec.h, core/config/device, Flutter model/settings, schema and host/codec tests. DS3231 and DS1307 UTC conversion with validated pins and speed, 0x68, oscillator and date checks. I2C calls bounded to five ticks per transaction. Zig host passed, production 121664 static RAM and 666405 flash. Flutter analysis clean and 27 tests passed. Pre-RTC debug APK built successfully. RTC circuit and bus timeout behavior unverified. Next servo and compatibility protection.

### Servo and compatibility
- LEDC 50 Hz / 14-bit servo calibration and release timeout in core/config/device, Flutter Pins/Controls/Automation, action format and tests. Raw duty rejected on servo bindings. Config version 2 required to replace extended snapshots. Interlock failures now drop the pending sequence. Native host and ESP32 builds passed (121664 static RAM, 667525 flash). Analyzer clean, 27 tests passed. No servo hardware test. Next separate bounded sensor worker.

### P1.1 sensor worker
- Added sensor_io.h, sensor_codec.h, sensors.dart and integrated six slots into atomic config, GPIO leases, rule evaluation, Controls and Pins. HC-SR04, DHT11/DHT22, DS18B20, BH1750 and BME280 compiled. Native suite passed including simulated stale sensor, I2C and checksum tests. Target 122624 static RAM, 676045 flash. Analyzer clean and 28 Flutter tests passed. No external readings measured. Next output dependencies, arithmetic, dry run and release checks.

### P1.2 typed arithmetic and output transitions
- core, device, rules, Flutter builder and model. Leaf-local X is the measured value plus, minus, multiplied or divided by a bounded constant. Commanded output predicates use the preceding dispatch value, and cyclic dependencies are rejected. Added simulated property inputs and UTC history when valid. Host checks and production build passed (122880 static RAM, 677301 flash), analyzer clean and 28 tests passed. Read-only API 36 emulator started for Android integration. Next shared fixtures and UI checks.

### P1.5 local release checkpoint, 2026-12-19

- Source commits c6116bf (continuous ON), da52b33 (firmware/main, host tests and protocol), 854f98f (Flutter and Android runtime, tests and version), ed3100e (CI, budget script and docs). Checklist marks local implementation and available automated checks only. Physical verification remains open. No Phase 2 implementation.
- Zig C11 host regression with warnings as errors passed after correcting maximum-on arbitration. PlatformIO pio run -d firmware passed for ESP32, including the existing legacy touch warning. python scripts/check-phase1.py passed for operation names, fixture size, image allocations and linker map. JSON parsed, CI YAML parsed locally. Hosted CI and iOS builds unobserved.
- ESP-IDF 5.5.3 reports 678457 / 2097152 program bytes and 123536 static RAM bytes. The 1040-byte static DRAM linker margin is tight. It does not measure runtime heap. Record authenticated free heap, largest allocation, task stack watermarks and scheduling latency under sensor and BLE load before deployment.
- dart format --output=none --set-exit-if-changed lib test integration_test passed on 18 files. flutter analyze --no-pub clean. Flutter unit/widget suite passed 31 tests. flutter test integration_test -d emulator-5572 --no-pub passed 2 on API 36, covering simulated MTU 23 BLE recovery and local SQLite/protected-key persistence. No physical phone or ESP32 used.
- flutter build apk --debug and --release passed. aapt confirmed 2.0.0+2 on both, apksigner verified debug v2. Release requires production signing. Artifacts and verified SHA256SUMS.txt in artifacts/phase1-2.0.0/ (local only).
- Limits include six sensor slots, bounded arithmetic on the current property, five built-in timezone profiles, Android phone-zone adoption and schedules within Automation. Missing sensors require runtime fault handling even after a valid configuration commits. Bench checks must include sensor timing, relay cutoff, holdover and cold restart, RTC failures and reset preserving ownership-independent data. No flashing or reset performed.

~~~text
b9abe354a630e5e861897d0c9b38629b632a99fd30fa3da3b13686753897e4cc  bootloader.bin
99375fff782ea461edca624c82590f0519c7e3ceb29629eba99b86d58961a1b7  firmware.bin
512b9a10124c112dc54e07770352181f97fd940a810535e8e6ea82d3c74b9ae1  partitions.bin
c955f89b83ac3ac50f78fcee9fe3a80ca2c646bf089a6dd00893ff192ddb5821  pinlink-2.0.0-debug.apk
72c855bd1ba92bfe40d3a67ac12b9e4b3a72d8d138368c3fe92e987593db0710  pinlink-2.0.0-release-unsigned.apk
~~~

### Phase 1 follow-up, 2026-12-19

- firmware/main/automation.c now cancels delayed interval starts at window close. firmware/test/host.c checks the exclusive end and inclusive start across midnight. See docs/offline-v2.md for in-progress sequence behavior.
- Zig cc C11 host suite with -Wall -Wextra -Werror passed. pio run -d firmware passed, 678617 bytes program flash and 123536 bytes static RAM. python scripts/check-phase1.py passed with 1040 bytes static linker margin. Runtime heap, stack and latency still need a board.
- app/test/support/simulated.dart and simulated_integration_test.dart cover a dropped reset acknowledgement with disconnect, preserved device record, reauthentication and no automatic replay. dart format checked 18 files unchanged, flutter analyze --no-pub clean, flutter test --no-pub passed all 32. App production code unchanged. The earlier Android integration results and APKs still apply.
- Verified five SHA-256 entries in artifacts/phase1-2.0.0-window-fix/SHA256SUMS.txt. Updated firmware.bin is 679024 bytes, SHA-256 f8bfb4cdf64d82ca7d954d439432e076ad1e71db307de476e7941d948925975d. Other hashes unchanged.
- ADB detected an API 36 phone with PinLink installed. No serial port was present. No install, flash, pairing change or reset performed. Next step is the pending low-voltage bench checklist in docs/offline-v2.md with an authorized board. Phase 2 remains out of scope.

### Phase 1 COM3 and Android verification, 2026-12-19

- Installed Microsoft-signed Silicon Labs CP210x driver 11.2.0.167 from Microsoft Update Catalog after Windows Update failed. Elevated pnputil /add-driver silabser.inf /install exited 0. COM3 reported PinLink-ac83 before and after update.
- User authorized application-only upgrade. Installed partition table matched the build. Initial reads stalled or lost packets. Verified 16 KiB reads at 115200 baud with larger buffer saved the existing 2 MiB application to .tooling/backup-ac83-phase1/application.bin. SHA-256 61dcc1866b07bc3e974893e178addfe213e8e3ea9c9e6c722c0d80ec1e7443ef. esptool image_info checksum and validation hash valid.
- 87ec67e device.c, touch_state.h, host.c and docs/offline-v2.md. Zig cc host suite passed including simulated touch duration, hysteresis and interrupted gestures. pio run -d firmware and python scripts/check-phase1.py passed. 679181 program bytes, 123552 static RAM bytes, 1024 bytes static DRAM linker margin. esptool.py --chip esp32 --port COM3 --baud 115200 write_flash --flash_size keep 0x20000 firmware.bin verified. Erased only 0x20000 to 0xc5fff, excluding NVS, bootloader and partitions.
- STATUS and HEALTH reported IDLE, GPIO27 calibrated=1 and touchOK=1. Repeated idle readings in bytes showed 98304 free heap, largest block 94208, minimum free main stack 4520 and sensor stack 3436. No physical presses or external circuits tested. Loaded memory, latency, clock and autonomy checks remain pending.
- fb64951 sensors.dart and widget and Android sensor editor tests. Use advertised drivers, existing shared bus and alternate I2C address. dart format verified 19 files, flutter analyze --no-pub clean, flutter test --no-pub passed 33. flutter build apk --debug and --release with --no-pub passed. Release unsigned.
- Physical Android API 36 signing certificate mismatch prevented in-place upgrade. Preserved PinLink 1.0. Isolated Android copy .tooling/pinlink_adb_test used namespace and ID dev.pinlink.phaseonecheck and label PinLink Test. flutter test integration_test and subsequent sensor_editor_test.dart on phone passed 3 cases total (simulated MTU 23 recovery, SQLite/Keystore, sensor draft). adb install -r installed standalone 2.0 under separate ID. Granted Nearby Devices permissions, launched and verified five tabs and disconnected control gating via UI Automator.
- Real BLE scan did not find the board. COM3 stayed IDLE after OWNER RECONNECT attempts. Existing ownership and automatic reconnect are prerequisites. Specific cause unconfirmed. No reset or enrollment bypass. Next gate requires eligible owner reconnect or physical pairing. Verify config revision, BLE clock and external circuits then. Phase 2 untouched.
- artifacts/phase1-2.0.0-touch contains the following images. Separate-test is installed alongside 1.0.

~~~text
41c59e64d28a363cb747837b411b8088670c9ca9f0bcb60bce51d7c57cba34e4  bootloader.bin
ff21e30e0db8f30c9665db9a7e5b926837dbbe829b429a794e7df8f76866f3bb  firmware.bin
512b9a10124c112dc54e07770352181f97fd940a810535e8e6ea82d3c74b9ae1  partitions.bin
d2461ce8bc7e3670f5fcc474a79f5b126819da6422d0ff8fae3ebde04604677b  pinlink-2.0.0-debug.apk
e13d95cbb3512eee5ac0910701bc1f619a0d9943e1d2a9afb6719017e8b916df  pinlink-2.0.0-release-unsigned.apk
e73b65a979e6d012660fc1ebd9f14feaf7a94545126576cebda9f4fc9175b6c4  pinlink-2.0.0-separate-test.apk
~~~

### 2026-12-20 Phase 1 release checkpoint, live owner and timing evidence

- The earlier failed discovery entry remains historical. COM3 confirmed READY and the existing Android 1.0 app showed PinLink-ac83 authenticated and synchronized on production. ADB disconnected it normally. Automatic reconnect was disabled in revision 19. Preserved this user setting.
- Built a temporary application under .tooling/p1_owner_probe with one serial-triggered, non-enrollment advertising window for an existing owner. Its diagnostic command reported owner present, automatic reconnect off, revision 19 and invalid cold clock. No bond removal, new enrollment or config mutation. The phone's existing OS bond allowed the isolated 2.0 package to connect without copying protected app data. Active telemetry sometimes prevented UI Automator from reaching idle. Used ADB foreground app captures for the live checks.
- Android 2.0 discovered PinLink-ac83 as Supported at -54 dBm. COM3 READY and app authenticated and synchronized. Clock changed from invalid to valid with phone source. Settings displayed internal HOLDOVER 103 seconds after sync with no RTC, then SYNCHRONIZED / BLE after Sync from phone. Connected measurements in bytes: heap 97020, largest 94208, minimum free main stack 4328, sensor stack 3436. These readings are not full sensor load measurements.
- Connected Controls, Pins (4 configured), Automation (one enabled rule) and Settings inspected over ADB. Dry run of Button controls LED with simulated GPIO19 HIGH reported WHEN matched without an actuation command. Returned without saving. After normal disconnect COM3 showed revision 19, clock valid and owner present at uptime 246033 and again at 357532 ms. This verifies at least 111 seconds of holdover across those disconnected observations. No long-term drift claim.
- b39febd added firmware/test/target_timing.c, scripts/build-target-timing.py, docs and CI compile step. python scripts/build-target-timing.py succeeded. ESP32 serial fixture with actual esp_timer and simulated GPIO, no BLE or NVS, measured 130 ms debounce plus delay, 1000 ms maximum ON cutoff, pulses at 2000 and 4000 ms lasting 250 ms each. TIMING PASS. No external voltages measured.
- Restored artifacts/phase1-2.0.0-touch/firmware.bin using esptool.py --chip esp32 --port COM3 --baud 115200 write_flash --flash_size keep 0x20000. Hash verified for the 679584-byte production image. All writes were application-only. STATUS returned PinLink-ac83 IDLE. HEALTH returned GPIO27 calibrated=1 touchOK=1, heap 98304 largest 94208 mainMin 4520 sensorMin 3436. Diagnostic PROBE produced no response. Neither temporary image is installed. ADB confirmed PinLink Test remembers the board. Both Android packages remain installed separately. A new cold boot with touch-only policy needs a physical pairing window for reconnection and time sync. Automatic reconnect was not enabled.
- Zig C11 host suite passed with warnings as errors. python scripts/check-phase1.py passed. Static DRAM margin 1024 bytes. dart format checked 19 files unchanged, flutter analyze --no-pub clean, flutter test --no-pub passed 33. Verified all six artifact hashes. Earlier three physical Android integration tests used the same app source. Hosted CI not observed.
- Stop at the offline checkpoint. Physical press/release, external sensor circuits, RTC, connected loads, destructive reset and power-interruption checks remain pending. See docs/offline-v2.md. No Phase 2 work.

### 2026-12-20 Final Phase 1 production flash and migration

- User reported successful manual connection. Prior to this flash COM3 showed READY on the production firmware. PinLink 2 showed connected, synchronized, five configured pins. This is separate from prior diagnostic-window evidence.
- Migrated the one shared authenticated device through the app's schema-1 layout import. Matched by device ID. Kept the newer revision 20 and GPIO4 toggle. Restored both 1.0 widgets (GPIO25 PWM and GPIO32 gauge). Checked both definitions against the old database, verified all three on the connected dashboard and again in the upgraded release's offline view. No drafts pending, no theme override. No credentials or stale control commands copied. No board configuration applied.
- Turned off the old app's background service and enabled PinLink 2 background reconnect and notification permission. ADB confirmed only 2.0 running the foreground service, including after the APK update. Both installations had controller reconnect advertising disabled. Retained that setting. Android waits for the touch window. The manual connection report predates this final reflash. No new physical touch or automatic reconnection after the final reboot was observed.
- Explicit production reflash using esptool.py --chip esp32 --port COM3 --baud 115200 write_flash --flash_size keep 0x20000 firmware.bin, 679584 bytes, data hash verified. Only 0x20000 through 0xc5fff erased. No NVS or bootloader write. Post-flash PinLink-ac83 IDLE, GPIO27 calibrated and sampled, free heap 98240, largest block 94208, minimum free main stack 4520 and sensor stack 3436. Test probe absent. Cold boot pauses calendar execution until the next valid time source.
- 911f1d5 scripts/build-android-companion.py and docs/offline-v2.md. First release staging failed on a debug-only integration_test plugin. Excluded that plugin and generated registrant from staging, leaving the app tests and pinned runtime dependencies intact. Rebuilt successfully with python scripts/build-android-companion.py. zipalign -P 16 and apksigner verification passed. Used the existing development certificate for the secondary ID, no production key change. This optimized non-debuggable APK is for local use. adb install -r succeeded with label PinLink 2 and version 2.0.0+3. Original 1.0 remains for rollback, with its background service off.
- Zig host suite, python scripts/check-phase1.py, dart format (19 unchanged), flutter analyze --no-pub and flutter test --no-pub (33 passed) all successful. See earlier entries for Android integration, real BLE and serial timing tests. Deployment closed for Phase 1. External circuits, optional RTC, fault injection, destructive reset and long-run drift remain outside verified physical coverage. No Phase 2 work.
- Verified artifacts/phase1-final/SHA256SUMS.txt. The production flash used firmware.bin only.

~~~text
41c59e64d28a363cb747837b411b8088670c9ca9f0bcb60bce51d7c57cba34e4  bootloader.bin
ff21e30e0db8f30c9665db9a7e5b926837dbbe829b429a794e7df8f76866f3bb  firmware.bin
512b9a10124c112dc54e07770352181f97fd940a810535e8e6ea82d3c74b9ae1  partitions.bin
c47ae572236259456d235493ac9a2ed99b73b4d34cfa65ff372d8f73fa3eb23a  pinlink-2.0.0-local.apk
~~~

### Phase 2 authorized by user, P2.0
- Preserved 7642af6 on phase1-final-7642af6, work on phase2-offline-first. Zig C11 host passed, pio run -d firmware succeeded (679181 program, 123552 static RAM, 1024 static DRAM linker margin). python scripts/check-phase1.py matched production ff21e30e... . Prior idle heap 98240 bytes. Concurrent measurements pending. Reserve dispatcher headroom, limit TLS to a single worker and move scratch allocations out of static memory. No PSRAM.
- First test pass included the newly added THEN/ELSE regression. Existing 33 passed, new one failed with Map<String,Object> addAll type error. Centralized action defaults and keyed editors in automation_page.dart. flutter analyze --no-pub clean, flutter test --no-pub passed all 34. Next network isolation and provisioning.

### P2.1 Wi-Fi and time
- Added network.c/h, authenticated network command and Flutter Network settings with protected station credentials, hidden SSID, scan, reconnect, disable, forget and observed network diagnostics. IDF weak SNTP callback feeds bounded samples into the dispatcher, preserving BLE and RTC fallback. Disabled production UART command parser. Moved config scratch buffers to checked allocations. Legacy NVS host recovery/rollback suite passed.
- Initial build exceeded IRAM by 3012 bytes. Disabled optional Wi-Fi IRAM accelerators in sdkconfig.defaults. PlatformIO succeeded, 1121778 program bytes, 102684 static RAM, 21888 static DRAM linker margin. Analyzer clean after two brace lint fixes. 35 Flutter tests passed. Wi-Fi hardware and combined TLS memory not verified yet. LAN not admitted. Next Telegram transport and authorization.
- Standardized on installed 2.0 Android ID dev.pinlink.phaseonecheck to preserve newer data, display PinLink and version inside Settings. Legacy 1.0 uninstall pending verification of installed replacement.
