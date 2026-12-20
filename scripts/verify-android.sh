#!/usr/bin/env bash
set -euo pipefail

cd /workspace
flutter --version
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
# The owner's Android phone uses ARM64. Override for an alternate test device.
flutter build apk --debug --target-platform "${ANDROID_TARGET_PLATFORM:-android-arm64}"

mkdir -p artifacts
cp build/app/outputs/flutter-apk/app-debug.apk artifacts/tms-preview.apk
(
    cd artifacts
    sha256sum tms-preview.apk > SHA256SUMS
)
{
    printf 'revision=%s\n' "${BUILD_REVISION:-local}"
    printf 'builder_image=%s\n' "${BUILDER_IMAGE:-unspecified}"
    printf 'channel=%s\n' "${APK_CHANNEL:-android-debug-preview}"
    printf 'target_platform=%s\n' "${ANDROID_TARGET_PLATFORM:-android-arm64}"
    printf 'signing=debug\n'
    flutter --version
    java -version 2>&1
    sdkmanager --list_installed
} > artifacts/build-info.txt
