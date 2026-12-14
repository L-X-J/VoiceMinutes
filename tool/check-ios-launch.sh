#!/usr/bin/env bash
# Exercise a clean app container before XCTest installs the test host.
# Only fixed diagnostic labels are emitted. Never print the simulator log.
set -euo pipefail
app=net.icxl.app.voiceminutes
id=$(xcrun simctl list devices -j available | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
print(next(device["udid"] for os in sorted(runtimes, reverse=True)
    if "iOS" in os for device in runtimes[os] if device["name"].startswith("iPhone")))
')
echo "SIMULATOR_ID=$id" >> "$GITHUB_ENV"
xcrun simctl boot "$id" || xcrun simctl bootstatus "$id" -b
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app
for launch in first second; do
  log="$RUNNER_TEMP/launch-$launch.log"
  xcrun simctl launch --console "$id" "$app" > "$log" 2>&1 &
  for i in {1..70}; do
    if grep -q 'VM_LIBRARY_' "$log"; then break; fi
    sleep 1
  done
  sleep 4
  xcrun simctl io "$id" screenshot "$RUNNER_TEMP/ios-simulator.png"
  grep -Eo 'VM_LIBRARY_[A-Za-z0-9_./: -]+' "$log" || true
  grep -q 'VM_LIBRARY_READY' "$log" || exit 1
  xcrun simctl terminate "$id" "$app"
done
