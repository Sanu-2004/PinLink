#!/usr/bin/env bash
# GitHub's disposable Linux runner only. Never use an attached physical device.
set -euo pipefail
cd "$(dirname "$0")/../app"
serial=emulator-5568
device=(adb -s "$serial")
adb start-server
"$ANDROID_HOME/emulator/emulator" -avd PinLinkCI -port 5568 -accel on \
  -no-window -no-snapshot -no-audio -no-boot-anim -gpu swiftshader \
  -cores 2 -memory 2048 </dev/null &
pid=$!
cleanup() {
  timeout 8 "${device[@]}" emu kill >/dev/null 2>&1 || true
}
trap cleanup EXIT

start=$SECONDS
while true; do
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "::error::Emulator exited before Android finished booting"
    exit 1
  fi
  state=$(timeout 5 "${device[@]}" get-state 2>/dev/null || true)
  if [[ $state == device ]]; then
    boot=$(timeout 5 "${device[@]}" shell getprop sys.boot_completed | tr -d '\r' || true)
    if [[ $boot == 1 ]]; then break; fi
  fi
  elapsed=$((SECONDS-start))
  echo "Booting $serial, ${elapsed}s elapsed, ADB state ${state:-unavailable}"
  if ((elapsed >= 240)); then
    timeout 5 adb devices -l || true
    echo "::error::Android did not finish booting within four minutes"
    exit 1
  fi
  sleep 5
done

echo "Android ready after $((SECONDS-start))s. Starting all three integration suites."
timeout 10 "${device[@]}" shell input keyevent 82
timeout --kill-after=20s 8m flutter test integration_test/all.dart -d "$serial" --no-pub -r expanded
