#!/usr/bin/env bash
# A cold emulator may briefly show an ANR dialog for the system launcher.
# Never publish a screenshot until the app itself owns the focused window.
set -euo pipefail
app=net.icxl.app.voiceminutes
adb install build/app/outputs/flutter-apk/app-debug.apk
adb shell am start -W "$app/.MainActivity"
sleep 12
for attempt in {1..10}; do
  focus=$(adb shell dumpsys window | grep 'mCurrentFocus=' || true)
  case "$focus" in
    *'Application Not Responding: com.android.launcher'*|*'Application Not Responding: com.google.android.apps.nexuslauncher'*)
      adb shell input keyevent BACK
      ;;
    *" $app/"*)
      adb exec-out screencap -p > "$RUNNER_TEMP/android-emulator.png"
      exit 0
      ;;
  esac
  sleep 3
done
echo "The meeting app did not gain focus" >&2
exit 1
