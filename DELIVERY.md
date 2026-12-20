# Flutter build and release plan

The pilot has a Flutter Android Docker builder, verified GitHub Actions preview delivery, and an implemented optional signed-release workflow. Signing and Play distribution remain disabled pending owner configuration and release verification.

## Reproducible environment

Use a Linux Docker builder locally and on GitHub-hosted Linux runners. Pin the base image by digest, Flutter release and checksum, bundled Dart, JDK, Android command-line tools, platform and build tools, Gradle wrapper and dependencies. Commit the app lockfile. Record versions and the image digest alongside each artifact. Check compatibility on a clean runner before updating pins.

Mount only the application checkout. Exclude personal data, secrets, signing files and generated output. Key caches by toolchain, architecture and lockfiles. Verify a clean build with caches disabled. Use a physical Android phone for offline voice, reboot, battery saver and locked-screen alarms. Use a Windows runner for Windows binaries and a macOS runner for any future Apple builds.

## GitHub Actions stages

| Event | Checks and result |
|---|---|
| Push to a feature, fix, experiment, test, or documentation branch | Run the same verification and produce a downloadable debug preview before integration, even when pull request access is unavailable. |
| Pull request into `codex` | Read-only checkout, format check, Flutter analysis, unit and widget tests, migration checks and debug APK build. Attach reports to the revision. Keep signing and publishing credentials out of pull request jobs. |
| Push to `codex` | Test the integrated revision, produce a short-lived preview APK and record SHA, version and checksum. Exercise a disposable profile on the device. |
| Owner promotion to `main` | Validate the merged SHA and stage a distinct ARM64 debug artifact with its revision and checksum. Retain it for 30 days. The implemented protected release workflow signs and stages production artifacts only when the owner enables it. Play internal-track distribution requires its separate opt-in. Repository tokens have read-only access. No branch writes. |

Pin external actions to reviewed commit SHAs. Cancel obsolete verification jobs, serialize deployments and prevent an older run replacing a newer release. Use protected release environments and narrowly scoped credentials. Keep the previous successful artifact and deployment manifest. If verification fails, retain the previous deployment and report the failing revision.

## Download a staged APK

Open the repository's Actions tab, select the successful Flutter Android workflow run for the intended commit, and download the artifact. Topic branches and `codex` produce `android-debug-preview-<sha>-attempt-<n>`. An owner push to `main` produces `android-debug-release-staging-<sha>-attempt-<n>`. Each contains `tms-preview.apk`, `SHA256SUMS` and `build-info.txt`. The metadata identifies its architecture, commit, builder and debug signing.

Preview APKs use application ID `com.devdavinci.time_management_system.preview` with debug signing. Runners have separate disposable debug keys, so installing a later preview over an earlier preview can fail Android's signature check. Use a disposable profile and test data. The debug artifact staged after an owner promotion is separate from the optional protected signed-release workflow.

## Enable signed Android delivery

The `Android signed release` workflow only runs for `main` and requires repository variable `ENABLE_ANDROID_RELEASE=true`. Leave it unset until signing is configured. In GitHub Settings, create the `android-release` environment and restrict it to `main`. Enable required reviewers or other protection rules supported by your GitHub plan before enabling the repository variable.

Add the following environment secrets through GitHub Settings. Keep a separate safely stored copy of the signing key and passwords. Base64 is transport encoding and does not encrypt the key.

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Base64 of the binary release or Play upload keystore |
| `ANDROID_STORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_ALIAS` | Selected signing key alias |
| `ANDROID_KEY_PASSWORD` | Signing key password |

The workflow verifies that the selected revision is current on `main`, runs the same Docker-backed analysis and tests, builds an ARM64 signed APK and a signed App Bundle, verifies both signatures and checks the APK identity and version. The `android-signed-<version>-<sha>` artifact retains the two binaries, their SHA-256 checksums, signature reports and build metadata for 90 days. It stages files in GitHub Actions without publishing them by default.

Version codes use repository variable `ANDROID_VERSION_CODE_BASE` (default 100000), plus the signed workflow's run number multiplied by 100 and its run attempt. Choose an initial base above any prior distributed version codes and keep it fixed or increase it. Dispatch a new run when replacing an older signed artifact rather than rerunning an outdated attempt. Android and Play reject version-code downgrades, and the Play integration checks all visible existing versions before uploading.

For a local release build, supply the four values `storeFile`, `storePassword`, `keyAlias`, and `keyPassword` in an untracked `android/key.properties`; an absolute keystore path outside the checkout is recommended. Alternatively supply `TMS_KEYSTORE_FILE`, `TMS_STORE_PASSWORD`, `TMS_KEY_ALIAS`, and `TMS_KEY_PASSWORD` through process environment variables. Release tasks fail if credentials or a valid keystore file are absent. Debug builds need no release credentials.

### Optional Google Play internal track

Create the app in Play Console using `com.devdavinci.time_management_system`, configure Play App Signing, complete any required onboarding or initial manual release, and grant a dedicated Google Cloud service account access to upload releases for that app's testing tracks. Enable the Google Play Android Developer API and grant the service account `roles/iam.serviceAccountTokenCreator` on itself so the OAuth token action can request a scoped token.

The tested pilot toolchain targets Android API 35. Confirm Play Console's current target SDK and enrollment requirements before enabling uploads. If Play requires a newer target, validate the updated Flutter and Android toolchain before switching the release pipeline.

In the protected GitHub environment add secret `PLAY_SERVICE_ACCOUNT_JSON` with the service account key JSON. Set repository variables `PLAY_SERVICE_ACCOUNT_EMAIL` to its email and `PLAY_PACKAGE_NAME` to the exact app ID. Only after configuring these settings enable `ENABLE_PLAY_INTERNAL=true`.

The optional upload verifies artifact checksums and release metadata, checks version codes against Play, and uses a single Play edit to upload the bundle and set the internal track to a completed release. It checks current `main` again before committing the edit. No other track is modified. If a step fails before commit, the previous published distribution remains in place. The signed downloadable artifacts are already staged even if Play upload fails.

Decide your long-term signing channel before installing an app you intend to update in place. Play App Signing may use a different application signing certificate than your local upload key, so a sideloaded APK signed by that key may not be upgrade-compatible with Play-installed releases. Export user data before changing distribution channel and test a signed upgrade on synthetic records first.

### Optional GitHub Releases and Obtainium

For personal Android distribution, enable `ENABLE_GITHUB_RELEASE=true` after configuring the same protected release signing credentials. Successful owner promotions to `main` produce a signed APK, verify its revision and checksum, and publish a version tag such as `v1.1.100101` as the latest GitHub Release. Its version matches the installed Android version name, and the last component is the monotonically increasing Android version code. Publishing is performed by a separate job with release-write access. Failed builds leave the existing release available.

Install [Obtainium](https://github.com/ImranR98/Obtainium) on the phone and add this repository's URL as a GitHub source. Choose `tms-arm64.apk` as the asset. Private repositories require a narrowly scoped read-only GitHub token stored in Obtainium. Allow the Android installation permission for Obtainium, enable background installation, and install the production package through it. Some Android or Samsung settings can require user confirmation, so verify the first background upgrade on the actual device.

The existing preview uses a separate package ID and debug certificate. Export a backup, install the signed production package and restore the backup once. Keep the preview until the restored records have been verified. Future updates must use the same production signing key and a higher version code. Retain an encrypted offline copy of the signing key and its passwords. The app's normal offline data and functionality require no GitHub or Obtainium connection.

## Delivery channels

- Android first. Give the preview and daily-use installations distinct application IDs. Use a consistent signing key for each channel and monotonically increasing version codes. Start with downloadable APKs for manual installation. For store-managed updates, configure Play Console internal testing and signed Android App Bundles. Enroll the test account and verify upgrade over populated data. Plan signing continuity before relying on a sideloaded installation. Recover via a fixed build with a higher version code and a compatible data migration.
- Web preview after browser storage, refresh, offline behavior and capability checks pass. Deploy the Flutter web output to an access-controlled HTTPS site. Revalidate the entry page, cache versioned assets, show the build revision and offer refresh when updated. Restore the previous deployment on smoke-test failure.
- Windows after desktop storage and plugin checks. Publish a versioned Windows bundle from a Windows runner. Automatic installation requires a separate signed distribution channel.

The current checkout has an Android runner only. Flutter supports additional platform runners, but a web or Windows build needs its own platform integration before it can be delivered:

| Area | Web and Windows requirements |
|---|---|
| Database | The current `sqflite` runtime uses native Android storage; Windows can promote `sqflite_common_ffi` from a test dependency to a runtime dependency, initialize its database factory, and bundle the matching SQLite native library. A web implementation needs a compatible web-specific SQLite factory with its WebAssembly and worker assets, or another browser storage adapter, selected by platform. Verify version upgrades and backup round trips against the existing schema. [sqflite platforms](https://pub.dev/packages/sqflite), [FFI desktop setup](https://pub.dev/packages/sqflite_common_ffi), [Web SQLite setup](https://pub.dev/packages/sqflite_common_ffi_web) |
| Device capabilities | Android's native alarm scheduler, offline recognition, speech playback, exact-alarm settings and Storage Access Framework picker are exposed through platform channels. Other runners need respective adapters and tested capability-aware controls. A browser tab cannot guarantee Android-style exact wake-up alarms while a tab or browser is closed. |
| Deployment | Add the `web` and Windows runner files when these targets are selected. Build the web bundle and required assets in a compatible Docker environment; build Windows artifacts on a Windows runner with the required Visual Studio C++ tooling. The current GitHub workflow only verifies Android. [Flutter desktop support](https://docs.flutter.dev/platform-integration/desktop), [Flutter web deployment](https://docs.flutter.dev/deployment/web) |
| Data ownership | A browser's local storage is tied to its origin and browser profile and may be removed by site-data clearing. Desktop and Android keep separate local databases. Provide explicit export/import and test restore before treating any of them as the sole copy. |

The application already has logical backup and restore for the Android database. Validate an upgrade and restore on synthetic records before using it for real personal data. Cross-device synchronization requires a separate identity, data transfer and conflict-resolution design.
