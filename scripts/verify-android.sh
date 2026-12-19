#!/usr/bin/env bash
set -euo pipefail

cd /workspace
flutter --version
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter build apk --debug

mkdir -p artifacts
cp build/app/outputs/flutter-apk/app-debug.apk artifacts/tms-preview.apk
(
    cd artifacts
    sha256sum tms-preview.apk > SHA256SUMS
)
{
    printf 'revision=%s\n' "${BUILD_REVISION:-local}"
    printf 'builder_image=%s\n' "${BUILDER_IMAGE:-unspecified}"
    flutter --version
    java -version 2>&1
    sdkmanager --list_installed
} > artifacts/build-info.txt
