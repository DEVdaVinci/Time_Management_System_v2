#!/usr/bin/env bash
set -euo pipefail

cd /workspace
: "${TMS_KEYSTORE_FILE:?Missing release keystore path}"
: "${TMS_STORE_PASSWORD:?Missing store password}"
: "${TMS_KEY_ALIAS:?Missing key alias}"
: "${TMS_KEY_PASSWORD:?Missing key password}"
: "${ANDROID_VERSION_CODE:?Missing version code}"
test -f "$TMS_KEYSTORE_FILE"
[[ "$ANDROID_VERSION_CODE" =~ ^[1-9][0-9]*$ ]]
test "$ANDROID_VERSION_CODE" -le 2100000000
release_series="$(sed -nE 's/^version: ([0-9]+\.[0-9]+)\.[0-9]+(\+[0-9]+)?$/\1/p' pubspec.yaml)"
test -n "$release_series"
version_name="${release_series}.${ANDROID_VERSION_CODE}"

flutter --version
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --release --no-pub --target-platform android-arm64 \
    --build-number "$ANDROID_VERSION_CODE" --build-name "$version_name"
flutter build appbundle --release --no-pub --build-number "$ANDROID_VERSION_CODE" --build-name "$version_name"

mkdir -p release-artifacts
cp build/app/outputs/flutter-apk/app-release.apk release-artifacts/tms-arm64.apk
cp build/app/outputs/bundle/release/app-release.aab release-artifacts/tms.aab
apk=release-artifacts/tms-arm64.apk
aab=release-artifacts/tms.aab
build_tools="$ANDROID_HOME/build-tools/34.0.0"
"$build_tools/apksigner" verify --print-certs "$apk" > release-artifacts/apk-signature.txt
LC_ALL=C jarsigner -J-Duser.language=en -J-Duser.country=US -verify "$aab" > release-artifacts/aab-signature.txt
grep -Fq 'jar verified.' release-artifacts/aab-signature.txt

badging="$("$build_tools/aapt" dump badging "$apk")"
package_name="$(printf '%s\n' "$badging" | sed -n "s/^package: name='\([^']*\)'.*/\1/p")"
actual_code="$(printf '%s\n' "$badging" | sed -n "s/^package: .*versionCode='\([^']*\)'.*/\1/p")"
actual_name="$(printf '%s\n' "$badging" | sed -n "s/^package: .*versionName='\([^']*\)'.*/\1/p")"
test "$package_name" = com.devdavinci.time_management_system
test "$actual_code" = "$ANDROID_VERSION_CODE"
test "$actual_name" = "$version_name"

(
    cd release-artifacts
    sha256sum tms-arm64.apk tms.aab > SHA256SUMS
)
{
    printf 'revision=%s\n' "${BUILD_REVISION:-local}"
    printf 'builder_image=%s\n' "${BUILDER_IMAGE:-unspecified}"
    printf 'channel=android-signed-release\n'
    printf 'package_name=%s\n' "$package_name"
    printf 'version_code=%s\n' "$actual_code"
    printf 'version_name=%s\n' "$actual_name"
    printf 'apk_target_platform=android-arm64\n'
    flutter --version
    java -version 2>&1
    sdkmanager --list_installed
} > release-artifacts/build-info.txt
