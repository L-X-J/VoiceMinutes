#!/bin/sh
set -eu

cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing Xcode Cloud checkout}"
: "${CI_BUILD_NUMBER:?Missing Xcode Cloud build number}"
: "${CI_TEAM_ID:?Missing Xcode Cloud signing team}"

flutter_version=$(plutil -extract flutter raw .fvmrc)
export FLUTTER_ROOT="$HOME/flutter"
export PATH="$FLUTTER_ROOT/bin:$PATH"
export FLUTTER_SUPPRESS_ANALYTICS=true
git clone --depth 1 --branch "$flutter_version" https://github.com/flutter/flutter.git "$FLUTTER_ROOT"
flutter precache --ios
flutter pub get --enforce-lockfile
python3 tool/prepare_offline_asr.py --ios

# Generate Flutter's local Swift packages and build settings before Xcode
# resolves dependencies. Xcode Cloud signs the archive and its extension.
flutter build ios --release --config-only --no-codesign --no-pub --build-number "$CI_BUILD_NUMBER"
printf '\nDEVELOPMENT_TEAM=%s\n' "$CI_TEAM_ID" >> ios/Flutter/Generated.xcconfig
