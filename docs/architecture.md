# Architecture

## Optional networking and trust boundaries

The authenticated BLE owner provisions the station, bot and policy. Network work runs outside the actuator task. Only the actuator task may interpret Telegram results, authorize a bound callback and submit hardware changes. Network and policy generations invalidate stale responses. Default-deny sharing, an explicit account handshake and output dependency restrictions prevent a chat from delegating access. NVS credentials remain vulnerable to physical flash extraction. Telegram, the owner account, SNTP time and the public CA system are separate trust dependencies. See [network setup and limitations](network-telegram.md).

## Offline core

The controller's actuator task owns the hardware, revision, GPIO debounce and
automation state. The BLE host passes complete messages through bounded queues.
It never runs a GPIO operation. The main task services GPIO on a monotonic clock,
independently of advertising, connections and the mobile app. A separate indication
pump keeps one ATT indication outstanding at a time.

A two-record NVS journal carries configuration revision and CRC. The selected
record contains one canonical snapshot, including rules. Validation precedes writes
or hardware changes. Runtime output state, timers and history are RAM only.

The app separates BLE, command framing, connection/synchronization, and local data.
Authenticated identity keys local snapshots, drafts, preferences and layouts.
Offline edits are drafts. A reconnect starts a new command session and reads the
authoritative state. It never replays actuator commands.

## Threat model

On Android, the opt-in background reconnect service and the activity share one
Flutter engine. The service queues a GATT auto-connect for the last verified
controller. The existing encrypted GATT handshake and configuration sync still
run before the app accepts the connection. Background connection setup does not
send actuator commands or replay offline drafts.

The controller admits one owner. A short touch authorizes a bounded
first-enrollment window. The ESP32 requires a 16-byte-key, Secure Connections
bonded and encrypted link and compares the bonded peer identity on later
sessions. A fresh session seed is delivered inside that encrypted link.
Attempts are
rate-limited across BLE sessions. Neither phone address nor advertised display
name is the application identity.
The controller keeps a separate random static BLE address in NVS through power
cycles. This keeps the operating system's PinLink service cache separate from
the chip's factory address, which other firmware on the same board may have
used. If Android forgets the board, a short touch lets the same saved peer
identity replace its stale bond with a new 128-bit Secure Connections bond.
Automatic reconnect windows do not authorize replacement. A six-second touch
rotates the BLE address and clears the Bluetooth owner
and bonds while preserving the application identity and configuration. An owner-
authenticated factory reset from Android also clears the application identity,
GPIO configuration and rules.

With no display or keyboard, Just Works pairing provides no link-level MITM
resistance. Legacy SMP pairing is disabled at build time. The firmware checks
that the stored bond used Secure Connections and a 128-bit key. NimBLE's
separate Level 4 ATT policy would require MITM and is disabled for this
hardware. The two HMAC proofs bind the application session to the device
and fresh client and firmware nonces. Commands, responses and events also have
directional HMAC tags under a per-session key. A first-enrollment proxy could
relay traffic or deny service. Application tags protect command integrity, and
the BLE link provides confidentiality against passive listeners. A proxy
terminating two BLE links can observe the traffic it relays. Pair where you
control physical access to the device and its pairing window.

The default ESP32 build does not enable flash encryption, Secure Boot, or
encrypted NVS. A person with access to board flash can read, replace, or reset
stored data. Session seeds are ephemeral. See the pairing guide for the
ownership transfer and factory reset procedures.

## Rule evaluation

The first valid sample initializes each predicate. A level enters THEN once when
it becomes true and satisfies its duration. ELSE follows the transition back
to false after the level qualifies. When no pure level path is true, an AND/OR
expression can match with edge events from that evaluation cycle and the current
levels. An edge that passes the duration test is latched for the sequence. An
explicit level-only guard can cancel it. Slow ADC inputs provide their latest
valid filtered sample to the same evaluator. Thresholds have a hysteresis band
on release. Invalid or stale dependencies inhibit target outputs.

Disconnect applies the configured baseline and clears pending sequences and
BLE-originated pulses. New disconnected actions require rule and output opt-ins.
Editing the configuration replaces the runtime rule set and resets outputs to
their configured safe values. A pulse restoration carries the output generation
that created it, so a later command takes precedence. History is bounded in RAM.
