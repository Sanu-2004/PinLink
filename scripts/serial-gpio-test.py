"""Prepare and run the PinLink bare-board USB serial test."""
import argparse
from pathlib import Path
import re
import shutil
import time


ROOT = Path(__file__).resolve().parents[1]
ROW = re.compile(
    rb"SERIAL_GPIO pad19=(\d) debounced=(\d) valid=(\d) pad23=(\d) "
    rb"commanded=(\d) history=(\d+) applied=(\d) offline=(\d)"
)


def prepare(destination, phone_rules=False):
    destination = destination.resolve()
    if ROOT in destination.parents and ROOT / ".tooling" not in destination.parents:
        raise SystemExit("Inside this repository, put the fixture under .tooling.")
    destination.mkdir(parents=True, exist_ok=True)
    marker = destination / ".pinlink-serial-fixture"
    if any(destination.iterdir()) and not marker.is_file():
        raise SystemExit("Choose an empty directory for the fixture.")
    marker.touch()
    source = ROOT / "firmware"
    for filename in ("CMakeLists.txt", "platformio.ini", "partitions.csv", "sdkconfig.defaults"):
        shutil.copyfile(source / filename, destination / filename)
    shutil.copytree(source / "main", destination / "main", dirs_exist_ok=True)
    device = destination / "main" / "device.c"
    text = device.read_text(encoding="utf-8")
    fixture = (source / "test" / "serial_gpio_fixture.inc").read_text(encoding="utf-8")
    if phone_rules:
        fixture = "#define PL_TEST_PHONE_RULES 1\n" + fixture
        config = destination / "main" / "config.c"
        rule_fixture = (source / "test" / "serial_link_rules_fixture.inc").read_text(encoding="utf-8")
        with config.open("a", encoding="utf-8") as output:
            output.write("\n" + rule_fixture)
    replacements = {
        "static void serial_tick(uint64_t now) {":
            fixture + "\nstatic void serial_tick(uint64_t now, SerialGpioTest *test) {",
        '                if (!strcmp(line,"STATUS")) ESP_LOGI(tag,"%s %s",pl_device_name,pl_ble_state());':
            '                if (!strcmp(line,"STATUS")) ESP_LOGI(tag,"%s %s",pl_device_name,pl_ble_state());\n'
            '                else if (!strncmp(line,"TEST ",5)) serial_gpio_command(test,line+5,now);',
        "    ESP_ERROR_CHECK(pl_load_config() ? ESP_OK : ESP_FAIL);":
            "    ESP_ERROR_CHECK(pl_load_config() ? ESP_OK : ESP_FAIL);\n"
            "    SerialGpioTest gpioTest = {0};\n    serial_gpio_arm(&gpioTest);",
        "        serial_tick(now);":
            "        serial_tick(now,&gpioTest);\n        serial_gpio_tick(&gpioTest,now);",
    }
    for original, replacement in replacements.items():
        if text.count(original) != 1:
            raise SystemExit(f"Production code changed at fixture insertion point {original!r}.")
        text = text.replace(original, replacement, 1)
    device.write_text(text, encoding="utf-8")
    print(f"Fixture prepared at {destination}", flush=True)


def receive(connection, matches):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        row = connection.readline()
        if matches(row):
            print(row.decode("ascii", "replace").strip(), flush=True)
            return row
    raise SystemExit("Timed out waiting for the expected serial reply.")


def run(port, status_only):
    import serial

    connection = serial.Serial(baudrate=115200, timeout=0.2)
    connection.dtr = connection.rts = False
    connection.port = port
    with connection:
        if not status_only:
            connection.rts = True
            time.sleep(0.15)
            connection.reset_input_buffer()
            connection.rts = False
            receive(connection, lambda row: b"SERIAL_GPIO revision=1 armed=1" in row)
        connection.write(b"STATUS\r\n")
        receive(connection, lambda row: b"PinLink-" in row and b"IDLE" in row)
        if status_only:
            return
        for command, expected, history in (
            ("READ", 0, 0), ("HIGH", 1, 2), ("LOW", 0, 4),
            ("HIGH", 1, 6), ("LOW", 0, 8), ("HIGH 23", 0, None),
            ("READ", 0, 8),
        ):
            print(f"> TEST {command}", flush=True)
            connection.write(f"TEST {command}\r\n".encode("ascii"))
            row = receive(connection, lambda item: b"SERIAL_GPIO " in item)
            if history is None:
                if b"ERR unknown command" not in row:
                    raise SystemExit("The fixture accepted a command with extra arguments.")
                continue
            match = ROW.search(row)
            expected_row = (expected, expected, 1, expected, expected, history, int(history != 0), 1)
            if not match or tuple(map(int, match.groups())) != expected_row:
                raise SystemExit("Unexpected input, pad readback, automation history, or BLE state.")
    print("Serial GPIO test passed.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--prepare", type=Path, metavar="DIRECTORY")
    action.add_argument("--port", metavar="PORT")
    parser.add_argument("--status-only", action="store_true")
    parser.add_argument("--phone-rules", action="store_true",
                        help="prepare the temporary phone connect/disconnect rule fixture")
    args = parser.parse_args()
    if args.prepare:
        prepare(args.prepare, args.phone_rules)
    elif args.phone_rules:
        parser.error("--phone-rules requires --prepare")
    else:
        run(args.port, args.status_only)


if __name__ == "__main__":
    main()
