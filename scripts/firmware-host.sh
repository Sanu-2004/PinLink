#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
data_dir=${PLATFORMIO_CORE_DIR:-"$HOME/.platformio"}
cjson_dir="$data_dir/packages/framework-espidf/components/json/cJSON"
if [ ! -f "$cjson_dir/cJSON.c" ]; then
  echo 'Run pio run -d firmware before the host tests.' >&2
  exit 1
fi
output=$(mktemp -d)
trap 'rm -f "$output/pinlink-host"; rmdir "$output"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror \
  -Ifirmware/main -Ifirmware/test/fakes -I"$cjson_dir" \
  firmware/main/core.c firmware/main/automation.c firmware/main/wire.c \
  firmware/main/config.c firmware/test/host.c "$cjson_dir/cJSON.c" -lm -o "$output/pinlink-host"
"$output/pinlink-host"
