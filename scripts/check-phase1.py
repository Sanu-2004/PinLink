"""Check offline artifacts and fail on configuration/schema drift. No hardware I/O."""
from hashlib import sha256
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "firmware/.pio/build/esp32"
fixture = json.loads((ROOT / "protocol/fixtures/golden.json").read_text(encoding="utf8"))
schema = json.loads((ROOT / "protocol/v1.schema.json").read_text(encoding="utf8"))
ops = schema["$defs"]["command"]["properties"]["op"]["enum"]
for name in ("sync_time", "get_time_status", "get_time_sources", "test_rtc",
             "write_rtc", "subscribe_time_status", "reset_bluetooth", "countdown"):
    if name not in ops:
        raise SystemExit(f"Missing Phase 1 operation: {name}")
if len(json.dumps(fixture["phase1"], separators=(",", ":")).encode()) > 14000:
    raise SystemExit("Fixture exceeds configuration budget")
for name, size in (("bootloader.bin", 0x7000), ("partitions.bin", 4096),
                   ("firmware.bin", 0x200000)):
    image = (BUILD / name).read_bytes()
    if not image or len(image) > size:
        raise SystemExit(f"Image outside its flash allocation: {name}")
    print(name, len(image), sha256(image).hexdigest())
linkmap = (BUILD / "pinlink.map").read_text(encoding="utf8", errors="replace")
region = re.search(r"^dram0_0_seg\s+(0x\w+)\s+(0x\w+)", linkmap, re.M)
end = re.search(r"^\.dram0\.heap_start\s+(0x\w+)", linkmap, re.M)
if not region or not end:
    raise SystemExit("Missing DRAM region in linker map")
margin = sum(int(x, 16) for x in region.groups()) - int(end[1], 16)
print("Static DRAM linker margin in bytes (not free heap):", margin)
if margin < 0:
    raise SystemExit("DRAM overflow")
