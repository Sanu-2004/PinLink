# Pair PinLink over Bluetooth without a computer

## Reconnect and onboard LED

With **Settings → Reconnect advertising** enabled, an owned controller opens
25-second reconnect windows every minute after boot or an expired window.
These windows do not permit new enrollment or bond replacement. A deliberate
automation Bluetooth disconnect suppresses these windows until a reconnect
action or physical touch. Touch-only mode remains available.
Changing only reconnect advertising preserves running GPIO and rule state.
Remote permissions remain bound to the unchanged endpoints when their
revision can be saved. If that save fails or power is lost between commits,
remote permissions fail closed and must be reviewed again in the app.

The onboard GPIO2 LED uses short patterns after boot. A short flash every two
seconds means idle. Regular fast blinking means advertising. Two short flashes
mean connecting or authenticating. Steady light means authenticated. Three
short flashes mean a firmware fault. The authenticated onboard LED test briefly
overrides the pattern. Boards without a GPIO2 LED will show no light.
GPIO2 is a boot-strapping pin. Its LED polarity can be set at build time with
`PL_ONBOARD_LED_ACTIVE_LEVEL` (1 active high, 0 active low, -1 disabled).

You need an Android phone with PinLink installed, a powered ESP32 running the
current PinLink firmware, and its GPIO27 touch electrode. Use a charger or
power bank for the board. Bluetooth pairing now works directly on a fresh board
after the firmware is installed.

## Pair an Android phone

1. Power the board and leave the electrode untouched for two seconds so it can
   calibrate. The default electrode connects to **GPIO27**. See the
   [board wiring](hardware.md).
2. Turn on Android Bluetooth. Open **PinLink → Devices** and allow **Nearby
   devices** if asked. On Android 11 or earlier, allow location access and turn
   on location services for BLE scanning.
3. Hold the electrode for about **two seconds**, then release it. The board
   opens a **60-second** Bluetooth window.
4. Tap **Scan nearby** in PinLink. Select your **PinLink-XXXX** entry with the
   **Supported** label. Accept Android's pairing prompt for that board if shown.
5. Wait for the app to show a verified and synchronized connection.

Pair in a place where you control access to the board and the pairing window.
PinLink uses the first successfully authenticated bonded phone as the owner.

## Reconnect when you come back

After a disconnect, the board advertises briefly if **Reconnect advertising**
is enabled. If that window has expired, hold the electrode for about two seconds
and release to reopen it. In the foreground, PinLink retries the remembered
connection. You can also tap the **Reconnect** link icon under **Remembered
controllers**.

### Reconnect with the Android screen off

After pairing once, open **PinLink → Settings → Background reconnect** and turn
it on. Allow Android notifications if you want the ongoing PinLink notification
and its **Turn off** action. You can put the phone to sleep, switch to another
app, or remove PinLink from recent apps. With Bluetooth enabled, a short touch
on the ESP32 opens the window and Android can reconnect to the last verified
controller.

Android must be running with Bluetooth enabled. After a reboot, PinLink can
resume the enabled service after the phone's first unlock. If you force-stop it
or Android restricts it in the background, open PinLink again to resume it.
[Android Bluetooth background behavior](https://developer.android.com/develop/connectivity/bluetooth/ble/background)

## Pair again after Android forgets the board

Open a fresh pairing window with a two-second hold and release. In PinLink,
tap **Reconnect** for the saved controller, or tap **Scan nearby** and select the
board if you also removed it from the app. Accept Android's pairing prompt if
shown. The controller can replace the saved Bluetooth bond for its owner during
this touch window. Your saved pins and rules sync when the connection is verified.

If Android has changed its Bluetooth identity, use the six-second hold below
to pair it again. This preserves the board's pins and rules but clears saved
Wi-Fi credentials and Telegram access. Try ordinary reconnect first.

## Give the board to a different phone

Hold the electrode for **at least six seconds** and release it. The ESP32
restarts, clears its Bluetooth owner and bond records, and opens a fresh
pairing window. Its existing pins and rules remain saved. Set up Wi-Fi and
Telegram again if needed. Follow the pairing
steps above with the new phone or the previous phone.

## Erase the board settings

On the authenticated phone, open **Settings → Factory reset controller**, then
choose **Erase and restart**. This erases the board's pin configuration,
automation rules and Bluetooth ownership. The app clears its saved entry for
the reset controller after the board accepts the command. Pair again by
opening a short touch window after restart.

## Run a rule when the phone comes or goes

In **Automation → New rule**, choose **Android connected** or **Android
disconnected** under **When**, then choose an action. A disconnect rule can
drive an output when the rule allows offline operation and that output's
disconnect policy allows local automation. Apply the configuration to save it
on the ESP32.

## Use an input to connect or disconnect the phone

Pair the phone once and enable **Background reconnect** on Android. In
**Automation → New rule**, choose the digital or analog input under **WHEN**.
Under **THEN**, choose **Reconnect remembered phone** or **Disconnect
Bluetooth**. Save and apply the draft. Reconnect rules need **Allow
disconnected operation** because the ESP32 must run the rule while the phone
is away. The ESP32 opens a bounded reconnect window and Android initiates
the connection. Physical touch still authorizes initial pairing or bond repair.

For example, select **At or above** with an analog threshold and hysteresis,
set **THEN** to **Reconnect remembered phone**, and set **ELSE** to
**Disconnect Bluetooth**. For separate crossings, use one **Crosses above**
rule to reconnect and another **Crosses below** rule to disconnect. A disconnect
action ends the current session and stops advertising until another reconnect
request or short touch. Use hysteresis or a cooldown when a noisy input could
otherwise open and close the connection repeatedly.

For a blank board or a board running the earlier key-based firmware, see
[Build and flash the current firmware](build-test-release.md#flash-the-firmware-built-from-source).
Routine flashing with the same partition map keeps the board's stored settings.
