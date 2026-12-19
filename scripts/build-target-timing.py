"""Build an isolated ESP32 timing test. This script never flashes a board."""
from pathlib import Path
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
src = root / "firmware"
out = root / ".tooling" / "pinlink-target-timing"
main = out / "main"
main.mkdir(parents=True, exist_ok=True)
for name in ("CMakeLists.txt", "platformio.ini", "partitions.csv"):
    shutil.copyfile(src / name, out / name)
for name in ("core.c", "core.h", "automation.c", "sensor_codec.h"):
    shutil.copyfile(src / "main" / name, main / name)
shutil.copyfile(src / "test/target_timing.c", main / "target_timing.c")
(main / "CMakeLists.txt").write_text(
    'idf_component_register(SRCS "core.c" "automation.c" "target_timing.c" '
    'INCLUDE_DIRS "." REQUIRES esp_timer)\n', encoding="ascii")
(out / "sdkconfig.defaults").write_text(
    "CONFIG_FREERTOS_HZ=1000\nCONFIG_ESP_MAIN_TASK_STACK_SIZE=8192\n"
    "CONFIG_ESPTOOLPY_FLASHSIZE_4MB=y\n", encoding="ascii")
subprocess.run(["pio", "run", "-d", str(out)], check=True)
