"""Verify Android connect and disconnect rules on the isolated serial fixture."""
import argparse
import re
import subprocess
import time


STATUS = re.compile(
    rb"PHONE_RULE_TEST pin=(\d+) connected=(\d) pad=(\d) logical=(\d) "
    rb"history=(\d+) applied=(\d)"
)
SNAPSHOT = re.compile(rb"TEST snapshot revision=(\d+) hash=([a-f0-9]{64})")
ADVERTISING = re.compile(rb"PinLink-[a-fA-F0-9]{4} PAIRING_ADVERTISING")
PACKAGE = "dev.pinlink.phaseonecheck"


def wait_for(port, command, pattern, predicate, seconds=12):
    deadline = time.monotonic() + seconds
    next_poll = 0
    while time.monotonic() < deadline:
        if time.monotonic() >= next_poll:
            port.write((command + "\r\n").encode("ascii"))
            next_poll = time.monotonic() + 0.06
        row = port.readline()
        if b"PHONE_RULE_TEST unavailable" in row:
            raise SystemExit("The fixture could not install the temporary rules.")
        match = pattern.search(row)
        if match and predicate(match.groups()):
            print(match.group().decode("ascii"), flush=True)
            return match.groups()
    raise SystemExit(f"Timed out awaiting {command}.")


def state(port, expected, after=None, seconds=12):
    def matches(row):
        _, connected, pad, logical, history, applied = map(int, row)
        return (connected, pad, logical) == expected and (
            after is None or (history > after and applied == 1)
        )
    values = wait_for(port, "TEST LINK RULE STATUS", STATUS, matches, seconds)
    return int(values[4])


def pair(port):
    port.write(b"TEST PAIR\r\n")
    wait_for(port, "STATUS", ADVERTISING, lambda _: True)


def run(port_name, android, adb_path):
    import serial

    def shell(*args):
        return subprocess.check_output(
            [adb_path, "-s", android, "shell", *args], text=True, timeout=12
        ).strip()

    port = serial.Serial(baudrate=115200, timeout=0.05)
    port.dtr = port.rts = False
    port.port = port_name
    original = shell("settings", "get", "global", "bluetooth_on")
    if original not in {"0", "1"}:
        raise SystemExit("Unknown Android Bluetooth state.")

    try:
        shell("am", "force-stop", PACKAGE)
        shell("input", "keyevent", "KEYCODE_WAKEUP")
        shell("wm", "dismiss-keyguard")
        shell("svc", "bluetooth", "enable")
        with port:
            committed = wait_for(port, "TEST SNAPSHOT", SNAPSHOT, lambda _: True)
            initial = state(port, (0, 0, 0))
            pair(port)
            shell("am", "start", "-W", "-n", f"{PACKAGE}/.MainActivity")
            print("Waiting for the foreground app to reconnect automatically.", flush=True)
            connected = state(port, (1, 1, 1), after=initial, seconds=40)
            shell("svc", "bluetooth", "disable")
            state(port, (0, 0, 0))
            disconnected = state(port, (0, 1, 1), after=connected)
            state(port, (0, 0, 0))
            if shell("settings", "get", "global", "bluetooth_on") != "0":
                raise SystemExit("The phone was not offline during the disconnect-rule test.")
            shell("svc", "bluetooth", "enable")
            pair(port)
            state(port, (1, 1, 1), after=disconnected, seconds=50)
            wait_for(port, "TEST SNAPSHOT", SNAPSHOT, lambda row: row == committed)
            print("Both connection rules passed and the saved configuration was unchanged.")
    finally:
        shell("svc", "bluetooth", "enable" if original == "1" else "disable")
        shell("am", "force-stop", PACKAGE)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True, help="ESP32 serial port")
    parser.add_argument("--android", required=True, help="phone serial from adb devices")
    parser.add_argument("--adb", default="adb", help="ADB executable or path")
    args = parser.parse_args()
    run(args.port, args.android, args.adb)


if __name__ == "__main__":
    main()
