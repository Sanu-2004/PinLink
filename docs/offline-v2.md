# PinLink offline upgrade

Use the Android app and firmware from the same build. This is an engineering
build for low-voltage bench tests. No external circuit has been validated for
this revision. Never use this board as a safety interlock or a certified PLC.
The app cannot measure relay contacts or actual servo position.

## Upgrade without losing the device

1. Record your board ID, revision and pin assignments. Export the dashboard.
   A layout export does not contain the authoritative hardware configuration.
   For rollback, keep a private full flash backup from the same board. Treat
   the backup as sensitive because it can contain BLE bonds. Disconnect loads
   and power off external supplies before working on the board.
2. Keep the existing partition table and bootloader on an already provisioned
   matching build. Check the flash size and offsets against firmware/partitions.csv.
   With the owner's approval and the board in download mode, use the commands
   below from the repository root. Substitute the actual serial port.

~~~powershell
esptool.py --chip esp32 --port COM3 read_flash 0 0x400000 private-board-backup.bin
esptool.py --chip esp32 --port COM3 write_flash 0x20000 firmware/.pio/build/esp32/firmware.bin
adb install -r app/build/app/outputs/flutter-apk/app-debug.apk
~~~

3. Check the Android package signature before updating. A different signing
   certificate blocks an in-place update. Keep the installed app and rebuild
   with its original key instead of uninstalling and losing local data.
4. Reconnect and verify identity, revision, hash, pin roles and safe states
   before enabling any load. Do not erase NVS. Existing PL01 records load
   in place. The first changed configuration is written to the alternate
   slot. An older firmware may discard new fields on a subsequent save.
   Revert extended features with the current app first. If recovery requires
   restoring private flash, restrict it to the original device and review
   old credentials and schedule checkpoints before connecting loads.
   See the [build and installation guide](build-test-release.md) for a
   fresh board and initial provisioning.

## Configure a device

Pair through the existing physical touch window. On Pins, choose a mode,
then choose a hardware module or keep raw GPIO. A pin profile keeps the
GPIO number as identity. Use Add sensor module for separate sensor instances.
Pick both roles before saving. Assign RTC pins under Settings. Review and
apply the complete draft. Remove or disable dependent rules in that same
draft. A stale revision requires explicit reconciliation. If a worker is
sampling during Apply, the board can return BUSY. The draft remains local.
Retry after sampling completes. An unreachable sensor reports invalid data
and inhibits dependent rules. An accepted configuration cannot establish
that a component is electrically present.

Controls shows module readings, a short live trace and tap-through recent
snapshots. The app retains up to 60 measurement snapshots per board at
roughly 30-second intervals and 100 rule events for the current boot in
the local device record. Phone receipt time is distinct from controller
time. Traces restart on reconnect, invalid data or a telemetry gap.
A toggle with safe LOW has countdown actions for one timer per pin.
Choose **Countdown actions → Save / manage countdowns** to name and save
durations on this phone. Select a saved name from the same menu to start it.
Presets are scoped to the controller and GPIO and remain available after
restarting the app. They are not transferred to other phones.
Pause drives LOW, resume uses remaining time, cancel drives LOW. Timed LOW
can restore a previously commanded HIGH. New commands invalidate old
restoration. The continuous ON deadline is independent of restart and
extension. Expiry inhibits automation in that evaluation cycle. A running
timed HIGH continues on the ESP32 after the phone disconnects and returns
LOW at its deadline. Paused timers, timed LOW and manual overrides go safe
on disconnect. Faults, maximum-ON limits and newer commands can end a
countdown early. Power loss or reboot clears the running timer and uses the
configured safe startup behavior. A safe shutdown can override minimum relay
intervals. A relay must have an independent maximum ON duration.

## Electrical checklist

Use only 3.3 V GPIO signals and a common ground. Disconnect loads while
changing configuration. Use external hardware defaults so reset, high
impedance, loose wires and power loss do not energize equipment. No mains.

| Profile | Example wiring and constraints |
|---|---|
| LED or PWM dimmer | GPIO23 or GPIO18 through a suitable current-limiting resistor to the LED. Use an external driver for higher loads. |
| Button | GPIO19 to ground with pull-up and inversion as needed. GPIO34 through GPIO39 have no internal pulls. GPIO27 remains reserved. |
| Active buzzer, MOSFET, relay | Use a 3.3 V compatible driver and separate rated load supply. Add gate or base bias, flyback protection on inductive loads and suitable fusing. For active-low relay control invert logical values and provide an external pull-up. |
| Potentiometer, light, soil | ADC1, for example GPIO34. Keep signal within GPIO limits. Use raw dry/wet or dark/bright endpoint measurements. Equal endpoints disable percentage. Never assume a moisture percentage without calibration. |
| HC-SR501 | Verify the actual output voltage before connecting. First 60 s are ignored after configuration. Use the digital indicator for motion and inactivity. |
| HC-SR04 | Trigger on GPIO18 and echo on GPIO34, for example. Level-shift 5 V echo to 3.3 V. Add an external trigger pull-down. The worker bounds echo measurement and invalidates timeouts. |
| DHT11/DHT22 | Data on a free bidirectional pin with external pull-up to 3.3 V. Verify the module supports this supply and logic. Sample no faster than 1 s or 2 s respectively. |
| DS18B20 | Use external power and a data pull-up to 3.3 V. Blank ROM assumes only one device. Specify the 8-byte ROM in wire order for selection. Conversion is split across jobs. An 85 C power-up reading is conservatively rejected, including genuine readings at that exact value. |
| BH1750/BME280 | Share SDA and SCL, for example 21/22. Use external pull-ups to 3.3 V. Select the strapped address (0x23/0x5C or 0x76/0x77). The worker uses 100 kHz. |
| DS3231/DS1307 | Same bus, 0x68. Use DS3231 with compatible logic at 100 or 400 kHz. DS1307 requires its specified supply, bidirectional level shifting and 100 kHz. Check battery and charging circuit separately. |
| Positional servo | Use a separate regulated supply sized for stall current, shared ground and compatible signal level. Verify safe endpoints unloaded before motion. Set mechanical travel and pulse limits. A PWM widget sends a target angle only. At timeout the signal is released. Use a delayed angle action for a neutral return before timeout. |

See [board restrictions](hardware.md). Sensor references include the
[DS18B20 data sheet](https://www.analog.com/media/en/technical-documentation/data-sheets/ds18b20.pdf),
[BME280 compensation equations](https://www.bosch-sensortec.com/media/boschsensortec/downloads/datasheets/bst-bme280-ds002.pdf)
and [DHT22 timing](https://cdn-shop.adafruit.com/datasheets/DHT22.pdf).
Software-timed bus reads can fail under load. Bench-test with BLE active.
No calibration of distance, temperature, humidity or pressure was measured.

## Offline operation and time

On Automation select Show rules, then Schedules. Create a rule with a calendar
or interval WHEN. Choose days or a one-time date. Set duration to zero and
leave ELSE empty. An interval begins a fresh period at configuration install
or restart. Use a pulse for a short run, or delayed explicit actions for
a sequence. To operate untethered, enable disconnected operation on the
rule and autonomous mode on each target. Verify its safe state. A disconnect
applies the configured baseline. Eligible offline sequences remain queued,
while a cold restart discards pending work. Output conditions observe
commanded state on the next cycle. Do not use commanded state as feedback
that the load physically changed. Automatic schedules use the same rule
priorities, guards, ownership and safety dispatcher as other triggers.

Phone UTC sync is enabled by default after the owner handshake. It repeats
hourly in the foreground. Manual sync uses the same latency and freshness
checks. A change over five minutes pauses clock validity until reviewed.
The board accepts 2024 through 2099. A phone can supply incorrect time.
The uncertainty display includes a transport estimate and a 200 ppm drift
allowance, not measured oscillator accuracy. Holdover defaults to 24 hours
and can be configured from 1 to 72 hours. Without a healthy configured RTC
a restart requires a new phone sync or successful network time sync. Relative timers do not require UTC.
To set an RTC, apply its bus assignment, sync from the phone, then write
UTC within a minute and test the readback. The firmware checks 24-hour
BCD dates and oscillator flags. It cannot know battery capacity. An invalid
or conflicting RTC cannot replace fresh phone time.

UTC is the default zone. Phone-zone adoption requires explicit Android
confirmation and Apply. Supported zones are UTC, India, US Eastern, US
Pacific and UK using fixed POSIX rules. No silent travel updates. A local
window includes the start and excludes the end, including across midnight.
Closing the window cancels any interval sequence still waiting for its
first step. A sequence already in progress can finish its remaining steps
while the clock stays valid. Use a pulse or maximum-on deadline when OFF
must survive a clock fault or a cancelled sequence.
Equal endpoints remove clock gating. The next local slot shown in the app
is a calendar preview, subject to actual clock validity and DST.

Only a normal transition into a new minute can trigger a calendar job.
The first observed minute, skipped minutes and nonexistent DST minutes
do not fire. For each due minute, the controller commits one high-water
mark to NVS before dispatch. The mark is shared by all jobs and survives
pairing reset. Repeated or earlier local minutes are skipped, including
after a backward correction or moving to a western zone. A far-future bad
clock can therefore suppress many future jobs. Power loss after checkpoint
and before actuation can skip that occurrence. No catch-up or replay.
No flash writes are made for measurement samples or countdown ticks.

## Ownership and recovery

Forget locally removes the app record and layouts. It does not unbond
the phone or transfer the board. Reset Bluetooth pairing stops background
reconnect and arms a fresh physical touch for 30 seconds. Hold for 1 to
2 seconds and release while connected. A six-second physical recovery
hold still works independently. On confirmation the board enters safe
state, clears bonds and ownership, rotates radio identity, restarts and
opens a bounded enrollment window. The device ID and committed hardware
configuration remain. Keep nearby phones under control during transfer.
An ACK means armed only. If uncertain, avoid touching for 30 seconds and
check authenticated reconnect before retrying. After transfer remove the
old system bond in Android or iOS Bluetooth settings and scan again.
Factory reset is separate and destructive. Existing Just Works relay and
physical NVS risks remain. See [architecture](architecture.md).

## Hands-free checks on a configured board

Use the original ESP32 USB serial port at 115200 baud with newline-terminated
commands. Keep DTR and RTS deasserted to avoid unintended reboot.

- `STATUS` reports the public device name and BLE lifecycle.
- `HEALTH` reports the touch GPIO, calibration completion, recent successful
  sample, free heap, largest block and main and sensor stack watermarks in
  bytes. It is limited to one report per second. A valid sample does not
  demonstrate physical press detection.
- `OWNER RECONNECT` can request one bounded, non-enrollment advertising
  window per boot while idle. It requires existing ownership and the
  automatic reconnect policy. It does not replace touch for enrollment,
  bypass authentication, reset bonds or change pin configuration. A person
  with USB access can cause this brief radio exposure. The shared BLE state
  label PAIRING_ADVERTISING also covers owner-only advertising.

GPIO27 remains the default touch electrode. The controller calibrates on
80 samples at 20 ms intervals and debounces press and release for 80 ms.
Invalid samples or gaps over 100 ms interrupt a gesture. After calibration
the controller then requires release before another press can start.
Use the existing one-second pairing and six-second recovery procedures.
Do not hold the electrode during calibration.

For Android, verify the APK certificate before an in-place upgrade. A different
signing key requires a separate application ID for testing. Separate installs
do not share SQLite data, app settings or the owner's protected credentials.
Never uninstall the owner app to resolve a signature mismatch.

## Moving an older Android installation to PinLink 2

For an in-place update use the same application ID and signing certificate
as the installed app. If the old certificate is unavailable, keep the
original installation. The local secondary build uses the existing
`dev.pinlink.phaseonecheck` ID so it can update PinLink Test in place.
Its launcher name is **PinLink 2**. It cannot read the original app's
private database or secure storage.

1. On the same bonded phone, authenticate PinLink 2 with the controller.
   Check the revision and retain the latest controller snapshot. Never
   restore a stale snapshot to copy a dashboard.
2. Use Settings → Copy layout backup in each app. Keep both originals.
   Merge the schema-1 layout arrays, checking for duplicate widgets and
   incompatible pin bindings. Import the result in PinLink 2 using
   Settings → Import layout JSON. Import replaces the destination layout.
3. Turn off Background reconnect in the older app and enable it in
   PinLink 2. Keep Nearby Devices access and allow its foreground service
   notification. Use only one active controller app.
4. The phone's background service and the ESP32's reconnect advertising
   are separate settings. With touch-only advertising, hold GPIO27 for
   about one second and release to make the board visible. The phone
   can then reconnect automatically. After a cold boot without an RTC,
   calendar rules wait for a valid clock. Relative timers use uptime.

With Flutter dependencies cached, `python scripts/build-android-companion.py`
creates `artifacts/android-companion/pinlink-2-unsigned.apk`. Align it
and sign with the certificate corresponding to the secondary app before
installing with `adb install -r`. Increase the build number for subsequent
releases. The local release uses the existing development certificate for
upgrade compatibility. Use a separately managed distribution key for
public distribution.

## ESP32 timing test with simulated GPIO

Run `python scripts/build-target-timing.py` from the repository root with
PlatformIO on PATH. This builds a **test image only** at
`.tooling/pinlink-target-timing/.pio/build/esp32/firmware.bin`. It uses
the production GPIO engine and scheduler against memory-backed pins. It
does not start BLE, open NVS, initialize sensor hardware or use wall time.
CI compiles the image but cannot certify its timing on a board.

Only use a board approved for application replacement with loads isolated,
a verified backup and the matching factory partition at 0x20000. Substituting
this image interrupts normal control. Flash only the application partition,
monitor at 115200 baud from boot, then restore and verify the production
application. Never distribute the timing image as controller firmware.

The test simulates an input after 100 ms of safe startup. It checks
debounce plus execution delay, a one-second maximum ON cutoff and two
250 ms pulses on a two-second interval using the actual ESP timer.
The UART prints elapsed milliseconds for each transition and ends with
`TIMING PASS` or a failure line. Times measure scheduler behavior with
simulated pins, not voltage transitions or performance under radio load.

## Pending physical acceptance

- [ ] Measure free heap, largest block, task watermarks and deadline latency with six active sensors and BLE.
- [ ] Check relay inversion, minimum interval and cutoff, servo endpoints, PIR warm-up, DHT and OneWire disconnects, ultrasonic timeout and I2C address conflicts.
- [ ] Check external switch, LED, calibrated ADC and PWM with power cycling and interrupted commits.
- [ ] Test no-phone interval and calendar operation, DST fold, stale pause, restart without RTC, phone resync, and RTC oscillator-stop recovery.
- [ ] Check pairing transfer, unchanged identity and snapshot, old phone rejection and deliberate factory reset on a spare board.
