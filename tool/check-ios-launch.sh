#!/usr/bin/env bash
# Exercise a clean app container before XCTest installs the test host.
# Only fixed diagnostic labels are emitted. Never print the simulator log.
set -euo pipefail
app=net.icxl.app.voiceminutes
if [[ ${1:-} == --boot ]]; then
  id=$(xcrun simctl list devices -j available | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
print(next(device["udid"] for os in sorted(runtimes, reverse=True)
    if "iOS" in os for device in runtimes[os] if device["name"].startswith("iPhone")))
')
  echo "SIMULATOR_ID=$id" >> "$GITHUB_ENV"
  xcrun simctl boot "$id"
  exit 0
fi
id=$SIMULATOR_ID
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app
for launch in first second; do
  xcrun simctl launch "$id" "$app"
  data=$(xcrun simctl get_app_container "$id" "$app" data)
  log="$data/Library/Application Support/audio/vm-launch.txt"
  for i in {1..75}; do
    if [[ -s "$log" ]] && grep -q 'VM_LIBRARY_' "$log"; then break; fi
    sleep 1
  done
  sleep 4
  xcrun simctl io "$id" screenshot "$RUNNER_TEMP/ios-simulator.png"
  test -s "$data/Library/Application Support/v1.db"
  echo "Checking $launch library open"
  grep -q 'VM_LIBRARY_READY' "$log" || exit 1
  xcrun simctl terminate "$id" "$app"
  mv "$log" "$RUNNER_TEMP/vm-launch-$launch.txt"
done
