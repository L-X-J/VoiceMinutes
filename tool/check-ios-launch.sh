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
bundle=build/ios/iphonesimulator/Runner.app
widget="$bundle/PlugIns/OfflineModelWidget.appex"
test -s "$widget/OfflineModelWidget"
codesign --verify "$widget"
test -s "$bundle/Frameworks/onnxruntime.framework/onnxruntime"
test -s "$bundle/Frameworks/SherpaOnnxC.framework/SherpaOnnxC"
assets="$bundle/Frameworks/App.framework/flutter_assets/assets"
test -s "$assets/probe.wav"
for file in assets/offline_asr/*.{json,NOTICE,LICENSE}; do
  cmp "$file" "$assets/offline_asr/${file##*/}"
done
vad="$assets/offline_asr/silero_vad.onnx"
cmp assets/offline_asr/silero_vad.onnx "$vad"
test -z "$(find "$bundle" ! -path "$vad" \( -iname '*.onnx' -o -iname '*.tar.bz2' -o -iname 'x-asr-tokens.txt' \) -print -quit)"
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" "$bundle"
data=$(xcrun simctl get_app_container "$id" "$app" data)
version=$(python3 -c 'import json; print(json.load(open("assets/offline_asr/manifest.json"))["version"])')
models="$data/Library/Application Support/offline-asr/$version"
mkdir -p "$models/downloads"
cp "build/asr-probe/$version/"*.tar.bz2 "$models/downloads/"
for launch in first second; do
  xcrun simctl launch "$id" "$app"
  data=$(xcrun simctl get_app_container "$id" "$app" data)
  log="$data/Library/Application Support/audio/vm-launch.txt"
  for i in {1..240}; do
    if [[ -s "$log" ]] && grep -q 'VM_LIBRARY_' "$log"; then break; fi
    sleep 1
  done
  sleep 4
  xcrun simctl io "$id" screenshot "$RUNNER_TEMP/ios-simulator.png"
  test -s "$data/Library/Application Support/v1.db"
  test -s "$models/ready/x-asr-encoder.onnx"
  test ! -e "$models/downloads/x-asr.tar.bz2"
  echo "Checking $launch library open"
  grep -q 'VM_LIBRARY_READY' "$log" || exit 1
  xcrun simctl terminate "$id" "$app"
  mv "$log" "$RUNNER_TEMP/vm-launch-$launch.txt"
done
