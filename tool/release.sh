#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VM_KEYSTORE:?Set VM_KEYSTORE to a private PKCS12 file}"
: "${VM_PASSWORD_FILE:?Set VM_PASSWORD_FILE to a private password file}"
: "${ANDROID_HOME:?Set ANDROID_HOME}"
tools="$ANDROID_HOME/build-tools/36.0.0"
out="${1:-build/distribution}"
mkdir -p "$out"
manifest=$(awk '/^version:/ {print $2}' pubspec.yaml)
version=${manifest%+*}
build=${manifest#*+}
base="VoiceMinutes-$version"
flutter pub get --enforce-lockfile
python3 tool/prepare_offline_asr.py
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --release --no-pub
cp build/app/outputs/flutter-apk/app-release.apk "$out/$base.apk"
flutter build appbundle --release --no-pub
cp build/app/outputs/bundle/release/app-release.aab "$out/$base.aab"
flutter build apk --release --split-per-abi --target-platform android-arm64 --no-pub
cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk "$out/$base-arm64.apk"
for apk in "$out/$base.apk" "$out/$base-arm64.apk"; do
  python3 tool/check_apk.py "$apk"
  "$tools/aapt" dump badging "$apk" | grep -F "package: name='net.icxl.app.voiceminutes' versionCode='$build' versionName='$version'"
  "$tools/apksigner" verify --verbose --print-certs "$apk"
  "$tools/zipalign" -c -P 16 -v 4 "$apk" | tail -1
done
python3 tool/check_apk.py "$out/$base.aab"
jarsigner -verify "$out/$base.aab"
(cd "$out" && sha256sum "$base.apk" "$base-arm64.apk" "$base.aab" >SHA256SUMS)
