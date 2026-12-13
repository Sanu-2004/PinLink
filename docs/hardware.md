# Wiring and physical acceptance

Confirm your headers against the board markings. Disconnect external loads during
flashing and factory reset. Power down before changing wiring.

| Function | DevKit GPIO | Connection |
|---|---|---|
| Touch T7 | 27 | Small insulated conductive pad. Keep wiring short and electrode clear during boot calibration. |
| Digital output | 23 | GPIO → 330 Ω resistor → LED anode. LED cathode to GND. |
| PWM output | 18 | GPIO → 330 Ω resistor → LED or a 3.3 V-compatible test circuit. |
| Switch input | 19 | Switch to 3.3 V and configure a pull-down, or switch to GND with a pull-up and invert logic. |
| Analog input | 34 | Common-ground potentiometer or safe variable reference, kept within the ADC measurement range. External pull if required. |

Use common ground and 3.3 V logic. Never feed 5 V into GPIO. Inductive loads need
an external driver and flyback protection. Keep mains circuits out of this setup.
The controller is not a safety-certified PLC. Use physical protection for loads
that can cause injury, heating, or property damage.

GPIO 4, 13, 14, 18, 19, 21, 22, 23, 25, 26, 32 and 33 support digital input,
digital output and PWM. GPIO13 and GPIO14 are shared with the chip's external
JTAG interface. ADC1 supports 32, 33, 34, 35, 36 and 39. GPIO 34, 35, 36 and 39
are input-only with no internal pull.
Use the board manifest for all reservations, including UART0, boot straps, flash,
unexposed pins and variant-dependent GPIO16/17. A build for a confirmed WROOM
board with GPIO16/17 routed to headers and free of other functions can opt in
with `-DPL_ENABLE_WROOM_GPIO16_17=1`. The default touch GPIO is 27.
Compile-time options include PL_TOUCH_GPIO, PL_STATUS_GPIO, PL_PAIRING_SECONDS
and PL_RECONNECT_SECONDS. A status LED, if configured, must have a resistor and
use a distinct output candidate. The touch electrode can use GPIO4, 13, 14, 27,
32, or 33.

The DOIT DevKit V1 profile expects its onboard user LED on GPIO2, active HIGH.
Compatible-looking boards may use a different pin or have only a power LED.
With the GPIO2 header disconnected, connect to PinLink and choose **Pins →
Onboard LED → Test LED**. The authenticated test checks the digital pad level
and drives the LED for two seconds. It releases GPIO2 after the timer, on
disconnect or on fault. GPIO2 stays reserved in the normal pin editor and
automation rules. A board variant can select active LOW with
`-DPL_ONBOARD_LED_ACTIVE_LEVEL=0` or disable the test with a value of `-1`.

The ESP32 ADC uses 12-bit conversion and 12 dB attenuation. Calibration requires
usable factory eFuse data. Keep the analog experiment around 0.2–2.3 V for useful
original-ESP32 readings. Never exceed the supply rail or go below ground. Use a
multimeter or calibrated source to characterize individual boards. Raw count
thresholds are device-specific.

Safe LOW/HIGH are logical values and incorporate inversion. High impedance needs
external pull or driver design to establish a deterministic voltage during reset.
PWM uses four independent low-speed timer/channel pairs. Grouped writes execute
in order and have measurable skew. Rule changes, input faults and disconnect
policies may force outputs to a safe state. Use a suitable probe and record the
actual behavior before adding a load.

## Evidence checklist

Record board revision, firmware checksum, phone and OS version, wiring, timestamps,
observations and measurements for each completed row. All rows start pending.

| Check | Expected result | Evidence |
|---|---|---|
| Boot, touch and timeout | Quiet at boot, discoverable after touch, stops at configured timeout | COM3 showed IDLE before touch and PAIRING_ADVERTISING after GPIO27 touch. Both the Android phone and PC saw the advertisement. Formal timeout timing remains pending. |
| First enrollment | A short touch admits one securely bonded owner | Physical Android enrolled and synced keylessly after a Bluetooth-only reset. The isolated fixture opened the production pairing window over serial. |
| Unauthorized phone | A different controller cannot control GPIO while an owner is enrolled | Pending |
| Reconnect | Bonded phone reconnects via touch or configured short window | After ESP32 reset, the physical phone used its remembered controller entry and reached READY without new key entry. Serial opened the test window. |
| Android background reconnect | With Background reconnect enabled, the remembered phone reconnects while asleep and with the activity closed | On Android 16, the ESP32 reached READY in 1.3 seconds with the screen off and 6.0 seconds after the PinLink activity was removed with the phone still asleep. Serial opened the fixture's pairing window. |
| Android forgets the bond | The same owner can pair again within a short touch window and recover the same GPIO configuration | The previous firmware timed out. With the repaired serial fixture, Android accepted a fresh system bond and displayed verified sync. GPIO19, GPIO23 and the enabled Button controls LED rule matched the original revision and configuration hash. |
| Onboard LED GPIO2 | Android's authenticated test pulses the onboard LED and releases GPIO2 | Passed. COM3 observed HIGH for approximately 2000 ms and output disabled afterward. The user confirmed the light worked. |
| LED GPIO23 | Explicit HIGH and LOW work with a resistor | Pending |
| PWM GPIO18 | Meter or oscilloscope agrees with configured frequency and duty | Pending |
| Switch GPIO19 | Debounced transitions reach the app | Pending |
| ADC GPIO34 | Raw values and available calibrated readings follow a safe source | Pending |
| Reserved GPIO | Configuration is rejected before hardware changes | Pending |
| Reboot | Config and rules persist, startup outputs follow policy | Bare-board reset restored revision 1. GPIO23 stayed LOW with GPIO19 HIGH and startup evaluation disabled. External wiring power cycle pending. |
| Disconnect mid-pulse | BLE pulse is canceled and output reaches safe state | Pending |
| App restart | Saved device, layout and drafts persist. No commands replay | Pending |
| Bluetooth reset | A six-second hold clears Bluetooth ownership and bonds while preserving pins and rules | The isolated fixture invoked the reset on physical hardware. Revision and configuration hash matched before and after it, and Android established a fresh bond. |
| Factory reset | The authenticated Android command clears ownership, bonds and configuration | Simulated tests verified app acknowledgement and local forget, plus the firmware's new configuration epoch and persisted defaults. Physical destructive test pending. |
| Android connection triggers | Authenticated connect and disconnect transitions run once under the configured safety policy | Passed on the bare board with the isolated serial fixture. GPIO18 read HIGH on verified Android connect, then LOW, HIGH for the offline pulse, and LOW with Android Bluetooth disabled. Automatic reconnect drove it HIGH again. Saved revision and hash matched. |
| Input-driven Bluetooth actions | A condition can open the owner's reconnect window or disconnect and stop advertising | Passed on the bare board. A temporary RAM-only rule used GPIO21's internal pulls to open a window, then disconnect, then reconnect the remembered Android. The original saved revision and configuration hash matched. Analog crossings were tested in the firmware host suite. |
| Interrupted commit | Boot loads old or new valid revision. Bad data never actuates | Pending |
| Disconnected automation | GPIO19 controls GPIO23 with phone Bluetooth off | Serial test passed two HIGH/LOW cycles using GPIO19's internal pulls and GPIO23 pad readback. The Android app retrieved the matching history after reconnect. External switch and LED pending. |
| Analog hysteresis | GPIO34 threshold switches once. Noise inside the band causes no chatter | Pending |
| Delay and override | Guard cancels a pending action, timed override returns ownership | Pending |
| App conflict | Lost ACK reconciles. A stale rule edit shows explicit choices | Pending |

### Disconnected rule test

1. Wire the switch and LED as shown above. In Pins, configure GPIO19 as a
   debounced digital input and GPIO23 as a digital output with safe LOW and
   Allow local automation selected.
2. In Automation, choose Button controls LED. Map WHEN to GPIO19 and both
   actions to GPIO23, then enable Allow disconnected operation. Save the rule
   to the draft and apply the pins and rule together.
3. Disconnect the phone, turn off its Bluetooth, and start from switch LOW.
   Press and release the switch. Record the LED response and elapsed time.
4. Reboot with the switch LOW. Repeat the test with the phone still disconnected.
   With Evaluate on startup off, verify that booting with the switch already HIGH
   does not run the rule until a new qualifying transition occurs.

### Analog threshold and hysteresis test

Configure GPIO34 as an ADC input. Measure a low, middle, and high reading from a
safe source to choose a threshold and hysteresis band for this board. Create an
Analog hysteresis ON/OFF rule targeting GPIO23 and enable the required offline
policies. Take the signal above the threshold, vary it within the hysteresis band,
and take it below the release threshold. Record the measured raw counts or mV,
the output transitions, and whether it chatters.
