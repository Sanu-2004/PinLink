# Build a home project with PinLink

For PinLink 2.0.2, Android and the original ESP32-WROOM-32. Start with a button and an LED. Once the rule works, replace one part at a time with the sensor, timer or control you need.

[Plan a system](#1-plan-a-system) · [First build](#2-first-build) · [Pins and modules](#3-pins-and-modules) · [Dashboard](#4-dashboard) · [Rules](#5-rules) · [Time](#6-time) · [Telegram](#7-telegram) · [Recipes](#8-recipes) · [Recovery](#9-recovery) · [Agent checklist](#10-agent-checklist) · [Glossary of app terms](#11-glossary)

**Pick your path**

- **New to electronics?** Go straight to [First build](#2-first-build). Finish the button test before adding Wi-Fi.
- **Already paired?** Jump to [motion lighting](#a-motion-indicator-and-15-second-courtesy-light), [a switch and servo](#b-switch-starts-a-servo-sequence) or [a multi-sensor system](#c-motion-plus-darkness-with-a-remote-alert).
- **Looking up a word?** Open [wiring and readings](#board-wiring-and-readings), [automation and clocks](#rules-state-and-clocks) or [connections and diagnostics](#connection-permissions-and-diagnostics).

## 1. Plan a system

Write one sentence before touching the board. **When** someone enters **and** it is dark **for** two seconds, **turn on** a light. **When** the room clears, **turn it off**. If a sensor fails, the light should go off. Now each part has a job.

| Question | Example answer | Where it goes |
|---|---|---|
| What tells us something happened? | Motion sensor, light reading | Pins → input or sensor module |
| What should change? | LED | Pins → output, then Controls for a manual test |
| What counts as dark? | Measured raw reading below a threshold | Automation → WHEN |
| What should happen next? | HIGH, then LOW on exit | THEN and ELSE |
| What must work without a phone? | Both actions | Output disconnect policy and rule offline permission |
| What should survive reboot? | Configuration, safe startup, new events only | Apply and verify. A running timer is lost on reboot |
| Do I need a remote command or just an alert? | Alert only | Share the minimum readings and set up a notification |

### Can PinLink do it?

| Desired result | Fit and practical alternative |
|---|---|
| Switch, dimmer, timer, sensor alarm, servo target or combination of these on one board | Yes if the driver, voltage, pin roles and timing fit. Check the live board manifest under Pins. |
| Work offline after setup | Yes for elapsed timers and eligible rules. Calendar events need valid time. After power loss use phone time, network time or a battery-backed RTC. |
| Control from outside the home | Private Telegram chat over the board's Wi-Fi. The phone can use mobile data. No public port or home server. |
| Direct LAN dashboard, MQTT, voice assistant or two boards sharing a rule | No such transport in this build. Use BLE nearby, Telegram remotely or put related I/O on one board. |
| Unknown sensor | A compatible digital level or bounded analog signal may work as raw GPIO. A different serial protocol, I²C chip or complex waveform needs a driver. Picking a similar name cannot translate it. |
| Know whether a door moved or a relay closed | Commanded ON is only intent. Add an independent limit switch or feedback sensor. |
| Continuous rotation by angle, camera inference, precision motor control | A positional servo accepts a target. Other needs require appropriate hardware and control software. |
| Fire, gas, locks, medical, mains or flood protection | Use certified independent equipment. PinLink is a low-voltage experiment. A notification or software timeout cannot guarantee safety. |

**Vocabulary.** GPIO is a numbered chip signal. Use the printed GPIO number, never the header position. HIGH and LOW are logical on/off values. ADC measures an analog input. PWM switches rapidly to vary average drive. BLE is nearby Bluetooth. An RTC keeps clock time across power loss. A draft is an unapplied edit.

## 2. First build

### Prepare

1. For a blank board, follow [build and flash](build-test-release.md#flash-the-firmware-built-from-source) first. Install the matching Android APK. For an existing board, use the [upgrade checklist](offline-v2.md#upgrade-without-losing-the-device). A dashboard export cannot restore the controller.
2. Unplug power and disconnect loads. Gather a breadboard, insulated wires, a red LED, a 330 Ω resistor, a normally open button and an insulated GPIO27 touch pad. Use **3.3 V logic only**. Never feed a 5 V signal into an ESP32 pin. Avoid mains completely.
3. Wire the example below. GND means the common ground. The LED short leg is normally the cathode. Check the part. On a four-leg button, choose contacts that are disconnected until pressed.

```text
GPIO23 ── 330 Ω ── LED anode (+) → cathode (−) ── GND
GPIO19 ── push button ── GND
GPIO27 ── insulated touch electrode (reserved for PinLink)
```

### Connect

Power up and leave the touch pad alone for two seconds. Turn on Bluetooth. In **Devices**, allow Nearby devices. Older Android versions may also need location permission and services. Hold the pad for about **two seconds and release**. Tap **Scan nearby** within 60 seconds. Select the correct **Supported** board and accept the Android pairing request. Do this privately. The first successful owner controls the board. Wait for **Authenticated and synchronized**.

**Stop scan** ends discovery. **Open system settings** helps restore permissions. **Reconnect** uses a saved controller. **Disconnect** ends the current session and can change outputs. A saved name or Supported badge alone cannot authorize a write.

### Make the LED follow the button

1. **Pins → Find GPIO → 19**. Name it Button. Choose **Digital input → Button or switch**, **Pull-up**, **Invert logical value** on and debounce `30ms`. This makes a press read HIGH. Save to draft.
2. Set GPIO23 to **Digital output → LED**, name it Lamp, leave inversion off and choose **Logical LOW** as safe state. Choose **Return to safe state** for this first test. Save to draft.
3. **Preview and apply → Apply**. Read the changes before accepting. This writes the complete configuration to the ESP32. Wait for acknowledgement.
4. **Controls → Add widget**. Save a **Digital indicator** for 19 and a **Toggle** for 23. Press the button and check the indicator. Toggle the LED on, then off. Fix any mismatch before continuing.
5. **Automation → New rule**. Name it Button lamp. Choose **Is HIGH** on 19. In THEN choose **Set LOW or HIGH**, GPIO23, HIGH. In ELSE choose the same operation, GPIO23, LOW. Leave delays, duration and cooldown at zero.
6. **Dry run** with input 1 and then 0. Read the preview. Save to draft and apply. Release, press and release the physical button. The LED should follow. Check **Execution history**. Manual control may now require an override because automation owns 23.
7. To run unplugged from the phone, edit 23 to **Allow local automation** and the rule to **Allow disconnected operation**. Apply together. Disconnect BLE and create a fresh press and release. The board still needs power. Reconnect and check history. If either policy is missing, stop and check both.

## 3. Pins and modules

**Board pins** filters show Usable, Configured, Available or Reserved. Tap a row for capabilities and restrictions. **Test LED → Pulse LED** briefly drives the onboard LED on supported boards only. Confirm its pin is safe before testing. **Unconfigured** or **Remove** frees a pin after Apply. Remove dependent rules or disable them in the same draft. Repair old widget bindings separately.

Use 18, 19, 21, 22, 23, 25, 26, 32 or 33 as candidates when offered. Extra pins such as 4 depend on the actual firmware. For ADC1 start with 32, 33, 34, 35, 36 or 39 if exposed. GPIO34–39 are input only with no internal pull resistors. Leave touch, flash, boot, UART and reserved pins alone. Check [Espressif's GPIO table](https://docs.espressif.com/projects/esp-idf/en/stable/esp32/api-reference/peripherals/gpio.html) and [board notes](hardware.md).

| Editor choice | How to use it |
|---|---|
| Pin label, Mode, Hardware module | Name the real connection. Choose digital input/output, analog input or PWM first. Raw GPIO exposes the basic function. A profile adds relevant settings and constraints. Recheck fields after changing mode. |
| Invert logical value | Swaps logical polarity. With an active-low relay a logical OFF should de-energize the driver. Verify it unloaded through reboot. |
| Pull resistor, debounce | None for a driven signal, pull-up for a switch to ground, pull-down for a switch to 3.3 V. Debounce rejects short changes. Too much hides real presses. |
| Sample interval, filter strength | Shorter intervals update faster. Stronger smoothing reduces noise but delays transitions. Use raw ADC counts unless calibration is reported. |
| Raw at 0% and 100% | Record actual extremes for your potentiometer, light or soil probe. They can run in reverse order. Equal endpoints disable percentage conversion. Check the units of each rule. |
| Frequency, resolution, duty | Frequency is cycles per second. More bits give finer steps but reduce available frequency. The board checks channel and timer availability. Duty 0/500/1000 means 0/50/100%. |
| Minimum switching interval | Reject rapid relay changes. Allow enough time between commands and in timed actions. |
| Safe state / safe duty | LOW, HIGH, high impedance or a PWM duty. High impedance releases the pin. Use a physical bias resistor for a defined idle condition. PWM −1 releases the signal. |
| Maximum ON seconds | Controller-enforced upper limit where offered. Zero disables this limit when permitted. Prefer a finite limit and test it. This is separate from a requested timer. |
| Disconnect policy | Return to safe state is the conservative choice. Hold last value may leave equipment energized. Allow local automation permits eligible rules after disconnect. |
| Allow configured active safe state at startup | Explicitly permits an active startup state. Leave off unless you have tested the power-up behavior safely. |

### Pick a driver

These are independent wiring examples. Assign each GPIO once except for supported shared buses. Check the board's allocation result before rewiring. Use a compatible driver, separate load supply, common reference where required, appropriate fusing and inductive flyback protection. Do not power motors, coils or a servo from a GPIO.

| Part | Setup and first check |
|---|---|
| LED, Button or switch | Follow the first build. For a maintained switch use a level, for one action per press use an edge. |
| PWM LED | GPIO18 through a resistor for a small LED. Try 1000 Hz, 8 bits and a PWM slider. Start at zero. |
| Active buzzer, MOSFET driver, Relay | Select the compatible output profile, check driver polarity and external OFF bias. Use short bounded tests with the load disconnected. A passive sounder needs a suitable tone source. |
| HC-SR501 motion | Verify 3.3 V compatible OUT, use a digital input and allow 60 seconds after configuration before trusting readings. |
| Potentiometer, Analog light, Analog soil moisture | Feed a voltage within the ADC input range to GPIO34. Capture both extremes. Soil readings depend on the soil and probe. |
| Positional servo | Use a free PWM output and a separate rated servo supply with shared ground. Enter the manufacturer's minimum/maximum pulse widths in microseconds and travel in degrees. Begin unloaded near center. Stop before binding. Timeout releases the signal. |

### Multi-pin and bus sensors

Go to **Pins → Add sensor module**, choose the driver, name it, assign the requested roles and sample interval, then **Save to draft → Preview and apply**. Check the reading in Controls. Tap the sensor for recent samples. Invalid means missing data, never substitute zero. A draft sensor cannot give verified readings. Use **Remove from draft** to stage removal.

| Driver | Roles and caveats |
|---|---|
| HC-SR04 | Trigger output such as 18, Echo input such as 34. Use proper level conversion from a 5 V echo and an external trigger pull-down. Test distance against a ruler. A timeout is invalid. |
| DHT11 / DHT22 | Data on a bidirectional pin with a pull-up to 3.3 V and a compatible module. Sample no faster than 1s / 2s respectively. Read temperature and humidity. |
| DS18B20 | Externally powered, data pulled up to 3.3 V. Leave ROM hex blank for a single probe or enter the specific eight-byte ROM in wire order. An 85 °C reading is conservatively rejected. |
| BH1750 / BME280 | Light / temperature, humidity and pressure. Use the same SDA/SCL pair, e.g. 21/22, with suitable 3.3 V pull-ups. Match the address straps, 0x23 or 0x5C for BH1750, 0x76 or 0x77 for BME280. Two same-address parts need a supported alternate address. |
| DS3231 / DS1307 | Configure in Settings, not as a measurement tile. Address 0x68. DS1307 needs suitable supply, bidirectional level conversion and 100 kHz. |

## 4. Dashboard

Open **Controls → Add widget**. Pick a widget, compatible pin and label. Choose icon (automatic, light, power, sensor, timer), accent (theme, indigo, teal, orange), standard or large size and **Confirm before sending** for consequential operations. **Save widget** stores the layout on this phone. It does not change the pin mode.

| Widget | Behavior |
|---|---|
| Toggle | Requests an explicit HIGH or LOW. Use the countdown menu for timed commands. |
| Momentary | Press sends a fixed 150 ms pulse. Holding the screen does not hold the output indefinitely. |
| Pulse | Choose HIGH or LOW and width up to 60s. The prior state is restored unless a newer command supersedes it. |
| PWM slider | Adjusts duty on PWM or target degrees on a servo. Wait for acknowledgement. Released is different from a 0° target. |
| Digital indicator | Shows a live logical input such as motion or a button. |
| Analog gauge / graph / Numeric reading | See a current value, a recent trend or a number. Check its units and freshness before acting. |
| Grouped action | Add distinct compatible outputs and explicit target values. **Run group** sends one request. Pins switch sequentially. |

The widget menu offers **Edit**, **Repair binding**, **Move up** or **Delete** as appropriate. Repair after removing or changing a pin. Deleting a widget leaves its hardware configuration and rules intact. A pending command is awaiting the controller. On stale data reconnect before deciding whether to retry. Never blindly repeat a pulse.

**Countdown actions** accept durations from 1ms to one hour where offered. **Timed HIGH – restart** replaces the running interval. **Timed HIGH if idle** leaves an existing one alone. **Extend** adds time. **Pause at LOW** deactivates while preserving remaining time. **Resume** continues. **Cancel and set LOW** stops it. **Timed LOW then restore HIGH** is offered for eligible HIGH outputs without an active timer, excluding relays. Check maximum ON and disconnect policies independently.

With firmware 2.0.3, a running timed HIGH continues after Bluetooth
disconnects and goes LOW when the timer expires. Safety limits and newer
commands can stop it earlier. Reboot clears the timer. For a reusable duration,
open **Controls → Countdown actions → Save / manage countdowns**, add a name
and duration such as `20min`, then select that name from the countdown menu
to start the pin. Presets are saved on that phone for that controller and pin.

**Automation owns this output** means an enabled rule targets it. Use **Timed manual override** for a short, deliberate test. This can cancel queued work for that output. End the override or let it expire and create a fresh trigger. Do not expect a cancelled action to resume.

## 5. Rules

**Automation → New rule** starts blank. **Templates** can stage compatible GPIOs too. Review every assignment. Choose Button controls LED, Light threshold, Analog hysteresis, Sustained pulse, Two digital inputs AND, Motion light, Ultrasonic proximity, Fan above 28 C, Servo target or Daily light. A template is a starting point. Test with an LED before connecting a load.

**Find rule** searches by name. **Show rules** filters All, Schedules, Enabled or Disabled. Use **Edit**, **Duplicate** for a new variant or **Delete**. The enable switch stages a change. Apply edits, then **Refresh rule history** to see actual outcomes for this boot.

### WHEN determines what counts

- **Is HIGH / Is LOW** are levels. A false-to-true change starts THEN. A true-to-false change can start ELSE. A held level does not fire every sample. **Rises / Falls** are one-time events. First sampling establishes a baseline.
- Pick **Input pin**, **Analog GPIO**, a module **Measurement**, or **Watch commanded output**. A watched digital output can serve as a virtual switch. Keep the wiring safe because its physical pin also changes. Do not create a feedback cycle.
- **At or above / At or below** are levels. **Crosses above / below** require a transition. **Inside / Outside range** use two bounds. **Hysteresis** separates assertion and release to prevent chatter. For an above threshold of 280 and hysteresis 5, test 270 → 285 → 278 → 270. Expect one activation, no chatter around 280, then release.
- **Condition variable X** can use the reading or add, subtract, multiply or integer-divide by one constant. Avoid zero divisors and lost fractions. Use the displayed units. A raw ADC threshold is not a percentage. Select calibrated millivolts only when available.
- **AND group** requires every child, **OR group** at least one. **Add condition / Remove condition** changes membership. **NOT** reverses supported levels or groups. Two edges in an AND must occur in the same evaluation cycle. Combine a level and an edge for “button pressed while dark”.
- **Android connected / disconnected** refers to controller sessions. **Repeating interval** and **Local date or weekly schedule** are independent schedule triggers. See [Time](#6-time).

### When to act

| Option | Meaning and a useful test |
|---|---|
| Rule name and priority | Give it a unique purpose. Higher numeric priority wins a same-cycle conflict. The lower rule ID wins a tie. Safety takes precedence. Avoid two rules fighting over an output. |
| Condition duration | How long a condition must hold before it qualifies. Try 2s to ignore a brief flash. |
| Execution delay | Extra wait after qualification. Level rules cancel pending work if the condition stops holding. |
| Cooldown | Time during which new triggers are suppressed rather than queued. Too long can suppress an expected change. |
| Cancellation guard | A delayed edge is remembered. Add a level that must stay true, such as “enable switch HIGH”, to cancel it when permission disappears. |
| Evaluate on startup | Allows an already true level to fire after valid inputs arrive. Test power restoration with loads disconnected. Leave off to wait for a new transition. |
| Allow disconnected operation | Enables eligible local actions without the phone. Also choose Allow local automation for every target. A deliberately granted Telegram trigger has separate permission. |

### THEN and ELSE choose the action

Choose **Add action → Operation** on either branch. Each operation changes the fields below it. **Move action up** changes order. **Remove action** removes only that step. **Delay before this action** is relative to the previous step. The first step also waits the execution delay. A dependent sequence can be interrupted. Never rely on a final delayed OFF as the only protection.

| Operation | Parameters and purpose |
|---|---|
| Set LOW or HIGH | Output pin and explicit logical value. Prefer this for deterministic ON and OFF. |
| Toggle once | Reverse the current state once per trigger. A second trigger reverses it again. |
| Timed pulse | Output, value and pulse duration. Restores the earlier state subject to newer commands. |
| Set PWM duty | Pick a PWM output and duty 0–1000. A positional servo instead shows Target degrees within configured travel. |
| Grouped outputs | Add output or remove output and give each distinct target its own value. |
| Cancel named pending action | Give the delayed step a nonzero Pending action ID. In the cancelling action select that ID. Cancellation cannot undo an already completed write. |
| Reconnect remembered phone | Open a bounded BLE window. Enable offline operation and Android background reconnect. Initial ownership still requires touch. |
| Disconnect Bluetooth | End the session and stop advertising. Plan a physical touch or a separate reconnect trigger first. |
| Send Telegram notification | Choose a slot. Configure that slot for the same rule after Apply. Local actions should remain useful if delivery fails. |

**Preview** restates the draft. **Dry run → Simulated input values → Evaluate** predicts eligibility without driving hardware or sending alerts. For edges choose **Include previous sample** and supply before/after readings. A simulated schedule is not proof of timekeeping. Check actual activation, cancellation, faults and suppressed actions in **Execution history**.

**Capacity.** The current firmware has ceilings of six sensor modules, 32 rules, 31 expression nodes per rule, eight actions per rule across both branches, nine targets per group, 32 pending timers and 32 history entries. Keep expressions within four levels and 16 leaves. The shared 14,000-byte configuration limit or pin, bus and PWM resources can run out first. Shorten names or simplify rules if needed. Always check current capabilities and validation.

## 6. Time

**Fast entry.** A plain number uses the field's displayed unit. Use explicit units when switching between fields. The controller stores whole units and checks the original range. Calendar times use the clock picker.

| What you mean | Type this | Equivalent |
|---|---|---|
| Half a second | `500ms` | 500 in a millisecond field. Invalid in a whole-second field |
| Ten seconds | `10s` | 10,000 ms |
| Twelve minutes three seconds | `12min 3s` | `12*60*1000+3000` in ms or `12*60+3` in seconds |
| Twenty minutes | `20min` | `20*60*1000` in ms |
| One hour | `1hr` | 3600 seconds |
| A servo pulse width | `1.5ms` | 1500 µs. Use only within the servo's specified range |

In app fields multiplication and division precede addition and subtraction. Use one unit per product and exact conversions. For example `12*6000+3000` gives 75,000 ms, only 75 seconds. Check the preview before saving. A field's limits still apply even if the expression is valid.

### Pick the right timer

- **Pulse** for a short temporary change. **Countdown** for a manual timed state. **Delay** to wait between actions. **Maximum ON** to bound runtime independently.
- **Repeating interval** starts a fresh period on install or restart. **Repeat every** sets spacing. Equal **Window begins / Window ends** means no time gate. Otherwise a valid clock is needed. The start is included, the end excluded, and windows may cross midnight. Closing a window cancels a waiting first step. A started sequence may continue.
- **Local date or weekly schedule** uses controller local time. Pick **Local time**, then **Choose one-time date** or **Repeat weekly instead** and select days. For daily use all seven days. Set condition duration to zero and leave ELSE empty. For two independent times create separate ON and OFF rules. Configure a separate safe limit.

### Settings → Date & Time

**Automatic Bluetooth time** syncs after authentication and periodically while active. **Sync from phone** requests it now. Check the source, last sync, age, uncertainty and calendar status. A large disagreement can pause schedules. Verify against a trusted clock before **Review clock correction → Correct time**. **Controller timezone** determines wall-clock schedules. Choose UTC, India, US Eastern, US Pacific or UK. **Use phone timezone once** stages a supported zone. Apply it deliberately when traveling.

**Maximum holdover** limits reliance on a previously synchronized internal clock, normally 24 hours with choices up to 72. With no valid clock, ordinary elapsed delays and ungated intervals can still work, but calendars and Telegram HTTPS wait. A cold boot loses pending timers. Restore time from BLE, SNTP or a valid RTC.

**Optional RTC at 0x68**. Select None to omit it, or choose the actual chip. Set SDA, SCL and bus speed. Use a compatible shared bus. **Apply and test** commits the assignment and checks the chip. Sync from the phone, then **Write UTC to RTC** within a minute if the clock needs setting. **Test RTC** checks readback. A successful read cannot measure battery capacity.

## 7. Telegram

Skip this entire section for local-only use. Use an account and network you control. Keep credentials out of chat with helpers, source code, screenshots and exports.

### Get online

1. Connect by authenticated BLE. **Settings → Network → Scan networks** lists nearby networks. Select a 2.4 GHz WPA2 personal network or enter the hidden SSID (up to 32 bytes) and password (8–63 bytes). Enable **Automatic SNTP** for internet time. **Save and test connection**, then **Refresh** and verify connected status, IP and clock.
2. **Reconnect saved network** retries stored credentials. **Disable Wi-Fi** stops the station. **Forget Wi-Fi** removes saved credentials. Local BLE remains the recovery path.
3. In Telegram open the verified [BotFather](https://t.me/BotFather), send `/newbot` and follow its naming prompts. Dedicate one bot to this board. Copy the token directly into **Settings → Telegram → Bot token → Save token**. Do not send the token to the bot.
4. **Test bot without enabling control** checks access while polling is disabled. **Enable polling** allows the ESP32 to receive updates. **Open saved Telegram bot** opens the remembered bot link. Verify its username.
5. **Generate pairing code** and privately send `/pair CODE` to your bot within two minutes, replacing CODE with the temporary code. Stay connected by BLE. **Refresh and discard edits** reloads the board policy. Verify both sender and chat and tap **Approve user** only for your request. Cancel or wait for expiry if uncertain. There is one approved private chat.

### Share one control first

Under **Dashboard permissions** expand a configured item. Hidden is the default. Start with **Read state** and **Apply permissions and notifications**. Send `/menu` in the bot chat. Only explicitly shared items appear. Apply hardware and rule changes **before** granting access. Changed board configurations clear grants and alert definitions. Review and restore only what is needed.

| Permission or button | Effect |
|---|---|
| Read state / Shared readings | Shows state or selected sensor properties. Sharing temperature need not expose humidity. State hidden means a write-only grant. |
| Set ON / OFF or Set value | Allows direct writes where eligible. Constrain PWM or servo with Minimum and Maximum. A rule-owned output cannot be directly controlled here. |
| Allow remote automation trigger (ON / OFF) | For eligible watched digital outputs only. Review every listed effect. A confirmed transition can run those actions with BLE absent. It does not grant direct control of downstream outputs. Radio actions, cascades and unsafe dependencies can prevent this option. |
| Timed ON / Maximum seconds | Allows a bounded ON starting from OFF. Reply with whole seconds, `1min 5s` or `2*30+5`. Wait for confirmation. No timed grant on an automation trigger. |
| Cancel remote timer | Cancels the eligible timer created remotely and sets LOW. Does not take over a local timer. |
| Remote maximum ON | Extra cap in seconds. Zero uses hardware policy. A remote cap cannot extend the hardware cap. |
| Minimum seconds between commands | Per-item write spacing. Wait before sending the next command. |
| Read rule | Share all of its inputs and targets first. Allows status and recent outcomes, never remote editing. |
| Telegram dashboard preview | Review exactly which permissions you intend to give. Apply and verify the result on the bot. |

**In the bot** use `/start`, `/menu` or `/status` to open a new panel. One shared item opens directly. Otherwise choose a tile, **Previous** or **Next** for pages, **Devices** to go back, **Refresh** for current state. Select ON/OFF, a numeric preset, a value prompt or an allowed timed action. **Confirm** executes, **Cancel** backs out. `/cancel` returns to the menu. `/rules` or **Rule status → Next rule** browses shared rules. Use `/help` to reopen controls. Buttons expire after 60 seconds and old panels can be superseded. If a reply is late, refresh state before trying again.

The connected PinLink app receives state from the board about twice per second and reads a fresh snapshot on reconnect. Telegram shows a snapshot taken when the panel was generated. The offline phone has no live BLE readings.

### Notifications

1. Enable **Send to authorized private chat**. Set **Minimum interval** between sends. Quiet-hours Start/End are local minutes after midnight. For 22:00 to 07:00 use 1320 and 420. Equal values disable quiet hours.
2. **Add notification** creates a numbered slot (up to eight). Select **Event**, a shared source or rule, and the property. Choose motion/rising, inactive/falling, above, below, invalid reading, output on/off, timer expiry/cancellation, rule fired/fault/suppressed, restart, connection restored, clock lost/ready, schedule paused/completed/skipped, notification action or periodic summary. **Disabled** silences a slot without renumbering it.
3. For thresholds pick hysteresis and **Sustain for seconds**. For output events select Any, Bluetooth, Automation or Telegram origin when offered. **Cooldown** limits repeats for this slot. Periodic summaries require at least 60 seconds. Choose **Info**, **Warning** or **Urgent** to label severity. Do not assume priority delivery.
4. Choose a title up to 24 UTF-8 bytes and message up to 84. Example `{name} is {value} {unit} at {utc}. Missed: {drops}`. Values are read at send time. Apply, then **Send test notification**. Verify receipt and test the actual event separately.
5. For a custom rule alert, add **Send Telegram notification → slot 1** under THEN. Apply the rule. Restore the required read grants, then configure slot 1 as **Send notification action** for that same rule. Apply permissions. Dry runs send nothing.

Only one alert can wait and it expires after 30 seconds. Delivery is best effort. For lost access use **Deny all access** to clear permissions or **Revoke account** to remove authorization. **Erase bot and permissions** removes bot setup. If a token leaks, revoke it with BotFather and **Replace token and reset access**. Reauthorize deliberately. See [network diagnostics and limits](network-telegram.md).

## 8. Recipes

Build one recipe at a time. Each assumes the example pins are free, uses an LED or an unloaded mechanism, and requires **Save to draft → Preview and apply**. For standalone use enable offline permission on the rule and local automation on every target. Test on the phone first, then repeat with Bluetooth disconnected. Do not assume a dry run verified the wiring.

### A. Motion indicator and 15-second courtesy light

1. Configure GPIO19 as Digital input → HC-SR501, GPIO23 as LED. Warm up the PIR for a minute. Add Digital indicator on 19 and watch it go HIGH and LOW.
2. Create a rule **Rises** on 19 → **Timed pulse**, 23, HIGH, `15s`. Start from LOW. Keep ELSE empty. Use a maximum ON longer than the pulse, e.g. 20s.
3. Walk past it once. Watch for one pulse. A PIR held HIGH will not generate a new rising edge until it goes LOW. For a light that follows occupancy instead, use **Is HIGH → HIGH, ELSE LOW**. Do not run both versions on the same output.

### B. Switch starts a servo sequence

1. Pick a free digital output as the switch, e.g. GPIO4 where offered. Leave its external pin unloaded. Choose LOW safe state. Configure a free PWM output, e.g. GPIO13, as Positional servo. Verify the module's limits. Firmware accepts ordered endpoints within 500–2500 µs, travel up to 180°, 50 Hz and 14-bit resolution. Those limits do not guarantee your mechanism can travel that far.
2. Add Toggle on 4 and a PWM slider on 13. Test small moves around neutral **before** adding the rule. For a servo rated for these positions choose 85° and 95°. Set a finite signal timeout such as 10s for this five-second sequence.
3. Choose **Watch commanded output → GPIO4 → Is HIGH**. Under THEN choose **Set PWM duty → GPIO13 → 85°**. Add a second action with the same operation at 95° and **Delay before this action** `5s`. Keep the rule execution delay at zero.
4. Optional ELSE sets neutral at 90° if safe. Apply. Turning the switch ON commands the first position. Leave it ON for five seconds to see the second. Turning it OFF early cancels the pending level-dependent step. A signal timeout releases torque control. It does not command neutral.
5. For a long wait such as `20min`, decide whether you need torque during the wait. Avoid holding a stressed motor. Use a delayed command with a short release timeout when free movement is safe. A mechanism that must stay supported needs independent mechanical protection.
6. For remote use grant GPIO4 **Read state** and **Allow remote automation trigger** after reviewing every rule. Do not share direct write access to 13. Send `/menu`, select GPIO4 and test **ON → Cancel** first. Confirm only with a clear mechanism. A new ON transition requires an intervening OFF. Loss of the remote session can cancel pending remote work.

### C. Motion plus darkness, with a remote alert

1. Test the PIR alone on 19, a light probe on ADC1 GPIO34 and the LED on 23. Record bright and dark readings. Suppose darkness reads 700 and daylight 2600. If your signal is reversed, reverse the comparison.
2. Create **AND group** with **Is HIGH** on 19 and **At or below** 1000 raw on 34, hysteresis 150. Set condition duration `2s`. THEN set 23 HIGH, ELSE set 23 LOW. Add an independent maximum ON such as 60s. If the limit expires while the condition stays true, create a new false-to-true transition to rearm.
3. Dry run three combinations. Bright + motion should stay off, dark + no motion should stay off, dark + motion should qualify. Test the delay on the board. Cover and uncover the probe to check hysteresis. Inspect history for input faults.
4. Enable disconnected operation and target autonomy. Apply. In Telegram share the required input and output reads and the rule. Choose **Rule fired** for that rule with `2min` cooldown. Add quiet hours. Test notifications. Disconnect Wi-Fi and repeat the light test. Local operation should still work.

### D. Temperature-controlled fan simulator

Use a DHT22 with a 2s interval. Select its temperature reading and **At or above**, threshold 280 in tenths of °C and hysteresis 10. THEN turn the test LED HIGH, ELSE LOW. Test simulated 27 °C, 29 °C, 27.5 °C, 26 °C. Expect OFF, ON, ON, OFF. Add a **Reading invalid** alert separately. Do not use hobby automation for critical cooling. A real motor needs a suitable power stage.

### E. Scheduled light and repeating reminder

For daily lighting, create a **Local date or weekly schedule** at 18:00 every day → HIGH. Duplicate, rename, change to 18:15 → LOW. Set maximum ON to 20min. Test with times a few minutes ahead. For a separate reminder, choose **Repeating interval → 30min**, window 09:00–17:00 and pulse a different LED for `500ms`. Do not expect missed commands to replay after a reboot.

### F. Proximity or manual enable

Use HC-SR04 distance **At or below** 300 in tenths of cm (30 cm), hysteresis 50. Add an **AND** with a maintained enable switch HIGH. Pulse an LED briefly on entry. Change the group to **OR** only if either condition alone should activate it. Check unplugged-sensor behavior safely. An invalid required measurement can inhibit the rule.

## 9. Recovery

**Settings** shows app version, protocol, firmware and last synchronized memory. **Theme** follows System or forces Light/Dark. **Rename locally** changes the phone's label. **Background reconnect** lets Android try while the app is closed. **Reconnect advertising** stages a brief post-disconnect board window at higher power cost. Android permissions and battery policies can still delay it. **Safe state for new outputs** is a starting preference. Check each actual output.

**Copy layout backup** places JSON on the clipboard. Treat labels as private. **Import layout JSON → Import** replaces this phone's layout after confirmation. It does not rewrite pins or restore rules, credentials or pairing. **Forget on this phone** removes local data. The board may still be owned and online.

**Reset Bluetooth pairing → Request reset** requires physical confirmation. Follow the current prompt. A deliberate six-second electrode hold and release also transfers ownership. Pins and rules remain, but Bluetooth bonds, Wi-Fi credentials and Telegram access are cleared. **Factory reset controller → Erase and restart** also erases controller configuration and rules. Never use reset as a routine reconnect step.

| Symptom | Check in this order |
|---|---|
| No board | Power, Bluetooth, permissions, two-second touch and release, scan within a minute. If already owned, try Reconnect on the original phone. |
| Stale or unavailable | Wait for authenticated sync. Check the binding, warm-up, sensor power, shared reference and correct address. An unknown reading cannot establish OFF. |
| Draft or revision conflict | **Review conflict** against the latest board snapshot. **Discard draft** keeps the board version. **Reapply draft** deliberately submits the reviewed edits against the current revision. If an acknowledgement was lost, reconnect and read before retrying. |
| Output ignores a tap | Check ownership, fault, minimum interval, timer, maximum ON and override. Review history. Check the real load before issuing another command. |
| Rule works only with phone | Verify both offline settings, dependency health and fresh trigger. Check clock for schedules and startup policy after restart. |
| Bot empty or buttons expired | Verify polling, private account and grants after Apply. Send `/menu`. Open a fresh panel before confirming. |
| Bot slow or silent | Check signal, internet, valid time, bot status, conflicts and throttling. Remove competing pollers or webhooks for your dedicated bot. A slow response does not mean a command failed. |
| Running out of resources | Remove an unused module, simplify expressions or reduce concurrent timers. Check largest free block, PWM compatibility and serialized configuration size. |

## 10. Agent checklist

Use this prompt for a person helping you or an AI assistant. Never include credentials, temporary pairing codes, private chat IDs, a flash backup or your home address.

> I have PinLink version ___ and an ESP32 board marked ___. My modules and exact part numbers are ___. My goal is ___. Inputs mean ___. Outputs should rest at ___ and may stay active for at most ___. What must happen after phone loss, internet loss, invalid data and power restoration is ___. Free pins and bus addresses are ___. My timezone and time source are ___. Return a feasibility verdict, missing facts, wiring table, exact screen selections, test cases and safe rollback. Explain every unfamiliar term.

1. Classify as **supported**, **possible with external interface**, **needs software changes** or **unsafe**. Identify the limiting constraint. Ask for the exact supply, signal voltage, current and part datasheet when unknown. Never guess a pinout.
2. Inventory the authenticated board's existing pins, resources, rules and dependencies. Treat the manifest as authoritative. Preserve the current configuration and distinguish requirements in the specifications from the actual release.
3. Produce one row per wire with source, destination, signal direction, level conversion and idle behavior. Include power and ground. Flag shared addresses and conflicting pin roles.
4. Produce one row per rule with WHEN, THEN, ELSE, delays, cooldown, guard, priority, offline permission, startup and maximum ON. Trace every indirect effect of a remote switch. Avoid conflicting writers.
5. Test first with simulations and an unloaded indicator. Check both sides of thresholds, missing samples, repeated presses, interrupted timers, disconnect, reconnect and reboot. Record **expected**, **observed** and **untested** separately. Never claim a physical test from a simulation.
6. Apply only reviewed changes. Obtain the owner's agreement before physical actuation, resetting, flashing, replacing credentials or granting remote rights. Stop if wiring or consequences are unknown.
7. If a test fails, make the load safe first. Disable the affected rule, apply the reviewed change, verify actual outputs and inspect history. Restore the prior settings deliberately. Recheck remote grants after every hardware or rule change.

## 11. Glossary

Use **Find in page** for any word on a screen. The tables explain what it means for your project.

### Board, wiring and readings

| Term | Plain meaning |
|---|---|
| ESP32, DevKit, WROOM, firmware | The controller chip, its development board, the radio module family and the program stored on the board. Different ESP32 families have different pin maps. |
| GPIO, pin, input, output, I/O | General-purpose input/output. An input listens. An output drives a signal. A profile assigns a specific job to the pin. |
| V, mV, GND, supply, logic level | Volts measure electrical potential. 1000 millivolts equal 1 volt. Ground is the reference. A part's power voltage and its signal voltage may differ. |
| Digital, analog, HIGH, LOW, active-low, invert | Digital has two logical states. Analog varies over a range. An active-low device activates on a low electrical signal. Invert translates between logical state and physical level. |
| Floating, pull-up, pull-down, bias, high impedance | An unconnected input can drift. A pull resistor gives it a default level. High impedance means the controller releases a line, so external wiring determines its state. |
| Debounce, sample interval, filter | Ignore brief contact chatter, set the time between measurements, smooth noisy readings. Each can delay a response. |
| ADC, ADC1, raw counts, calibration | Analog-to-digital converter, its first hardware unit, the unconverted number (typically 0–4095 here), and mapping that number to measured units. A count alone is not a voltage. |
| PWM, duty, per mille, Hz, resolution, bit | Pulse-width modulation. Duty is the fraction of each cycle that is active. 250 per thousand is 25%. Hertz is cycles per second. More bits give more available output steps. |
| Channel, timer, allocation | Hardware resources used to generate waveforms and their timing. A free pin does not guarantee a compatible PWM timer. |
| Pulse, pulse width, endpoint, travel, neutral | A temporary signal, how long it lasts, either end of a servo mapping, its angular range, and a chosen resting position. Commanded angle is not measured angle. |
| LED, PIR, HC-SR501, HC-SR04 | Light-emitting diode, passive infrared motion detection, a PIR module and an ultrasonic distance module. Trigger asks for a distance reading. Echo carries the return pulse. |
| Relay, MOSFET, flyback, driver | A switched contact, an electronic power switch, a voltage spike when switching a coil off, and circuitry that handles a load. In a software menu driver also means the code for a particular sensor or actuator. |
| I²C, bus, SDA, SCL, kHz, address | A shared two-wire link. SDA carries data and SCL carries the clock. One kilohertz is 1000 cycles per second. The address selects one chip on that bus. |
| ROM hex, 1-Wire, 0x | A probe's factory identifier in hexadecimal, a single-data-line protocol, and a prefix for base-16 numbers using 0–9 and A–F. A ROM ID is different from an I²C address. |
| °C, % RH, hPa, lx, cm, tenths | Celsius, relative humidity, air pressure in hectopascals, light in lux and distance in centimeters. In fields marked tenths, multiply by ten. 45.5% RH becomes 455. Lux uses whole numbers. |
| Valid, invalid, stale, trace, telemetry | A usable reading, a failed reading, an old reading, a short graph and the stream of measurements or states from the controller. A graph gap means missing observations. |

### Rules, state and clocks

| Term | Plain meaning |
|---|---|
| Binding, widget, module, manifest | A link from a screen control to a configured pin, the control itself, a piece of hardware with a driver, and the board's list of supported roles and limits. |
| Draft, snapshot, revision, epoch, hash | Unsaved-to-board edits, one complete view, its change number, the configuration lifetime it belongs to, and a fingerprint used to identify changes. A revision conflict protects newer edits. |
| Threshold, hysteresis, range | A decision boundary, the margin needed to switch back, and the band between two bounds. Hysteresis avoids repeatedly switching near a noisy boundary. |
| Level, edge, crossing, baseline | A state that persists, a change of state, a reading passing a boundary, and the first known value used for comparison. |
| AND, OR, NOT, group, leaf, expression | All true, any true, reverse the answer, a collection of tests, one individual test and the decision formed from them. |
| Trigger, guard, duration, delay, cooldown | What starts a rule, what must remain true for a delayed event, time a condition must persist, time to wait before acting and time to ignore repeats. |
| Priority, pending ID, sequence, latch | Which rule wins, a number naming queued work, ordered actions and a remembered event that can act later. |
| Ownership, override, autonomous, safe state | A rule controls the output, a temporary manual exception, permission to act without the phone, and the fallback command chosen for faults or disconnection. A safe command depends on correct wiring. |
| Armed, suppressed, cancelled, fault, dry run | Ready and waiting, deliberately skipped, stopped before completion, a detected problem and a simulated evaluation without physical actions. |
| µs / us, ms, s, min, hr, uptime | Microseconds, milliseconds, seconds, minutes, hours and elapsed time since restart. 1s = 1000ms = 1,000,000µs. |
| UTC, local time, timezone, DST | Shared world time, the time on your local clock, rules mapping between them and daylight-saving adjustments. Use controller time for a schedule. |
| RTC, SNTP, sync, holdover, uncertainty | A real-time clock chip, internet time service, correcting the board clock, continued timekeeping between corrections and the estimated timing error. |

### Connection, permissions and diagnostics

| Term | Plain meaning |
|---|---|
| BLE, scan, advertising, pairing window | Bluetooth Low Energy, listening for nearby devices, the board announcing itself and the limited time during which a phone can connect. |
| Pair, bond, authenticate, encrypted, session | Establish trust, remember keys, verify the controller and owner, protect data in transit and use a particular connection. Telegram account pairing is separate. |
| RSSI, dBm, last seen | Signal strength, its radio power unit and the last observation time. −50 dBm is stronger than −85 dBm. Signal alone does not prove identity. |
| Protocol, version, ACK, timeout, retry | The rules for exchanging messages, the revision of those rules, a controller acknowledgement, a wait that ended without a result and another attempt. A lost ACK can occur after a successful write. |
| Wi-Fi station, SSID, WPA2, GHz, IP, DNS | A client of a router, the network name, wireless security, radio frequency unit, a network address and the service that translates names to addresses. A reason code is a connection diagnostic, not a password. |
| LAN, internet, HTTPS, TLS, CA | Local network, the wider network, protected web requests, the encryption and identity protocol, and the certificate authority used to verify a server. A wrong clock can prevent verification. |
| Bot, token, pairing code, user ID, chat ID | An automated Telegram account, its secret credential, a short-lived linking code and numbers identifying the sender and conversation. A token grants access to the bot. Never share it. |
| API, polling, webhook, polling conflict | A service interface, the board asking for updates, a competing push-delivery setup, and another client trying to receive the same bot's updates. Only one receiver should use the bot. |
| Policy, permission, grant, revoke, endpoint | The remote access settings, an allowed operation, permission given to an item, removal of authorization and a specific controllable or readable item. Policy revision is separate from hardware revision. |
| Origin, slot, severity, quiet hours, rate limit | What caused the event, a numbered alert definition, its importance label, muted local times and how often messages or commands are allowed. |
| Accepted, last accepted, dropped, failures | Alerts accepted by the Telegram service, uptime at the latest acceptance, discarded work and failed requests. Acceptance does not prove someone read the message. |
| Applied, rejected, coalesced, last result | Commands executed or refused, repeated queued notices combined and the latest reported command outcome. Check the actual state before another attempt. |
| B, bytes, UTF-8, JSON | A byte is eight bits. UTF-8 encodes text using one or more bytes per character. Emoji may exhaust a message limit quickly. JSON is the structured text used for layout backups and messages. |
| RAM, heap, minimum heap, largest block | Working memory, the pool for temporary allocations, the lowest free amount observed and the largest single piece available. A request can fail even when total free memory looks adequate. |
| Task, stack margin, dispatcher, sensor worker | A running job, unused space for its nested calls, the job coordinating commands and the job collecting readings. Low minimum stack is a warning for developers. |
| Flash, NVS, boot, reset, APK | Persistent chip storage, the settings area in it, program startup, restart or clearing selected settings depending on the action, and an Android installation package. |
| Unauthorized, busy, invalid pin/mode/payload | Verify ownership, wait or check automation ownership, choose a supported pin, check dependencies or correct rejected settings. |
| Resource exhausted, storage error, hardware error | A capacity limit, unsuccessful saving or a driver problem. Make loads safe and reconnect to read the last committed state before changing anything else. |

For diagnostic and implementation details see [firmware and Android builds](build-test-release.md), [offline operation](offline-v2.md), [network behavior](network-telegram.md), [protocol](../protocol/README.md) and [test evidence](../PROGRESS.md).
