# Flutter build and release plan

The pilot has a Flutter Android Docker builder and GitHub Actions verification workflow. Remote execution and signed distribution are verified separately.

## Reproducible environment

Use a Linux Docker builder locally and on GitHub-hosted Linux runners. Pin the base image by digest, Flutter release and checksum, bundled Dart, JDK, Android command-line tools, platform and build tools, Gradle wrapper and dependencies. Commit the app lockfile. Record versions and the image digest alongside each artifact. Check compatibility on a clean runner before updating pins.

Mount only the application checkout. Exclude personal data, secrets, signing files and generated output. Key caches by toolchain, architecture and lockfiles. Verify a clean build with caches disabled. Use a physical Android phone for offline voice, reboot, battery saver and locked-screen alarms. Use a Windows runner for Windows binaries and a macOS runner for any future Apple builds.

## Proposed GitHub Actions stages

| Event | Checks and result |
|---|---|
| Push to a feature, fix, experiment, test, or documentation branch | Run the same verification and produce a downloadable debug preview before integration, even when pull request access is unavailable. |
| Pull request into `codex` | Read-only checkout, format check, Flutter analysis, unit and widget tests, migration checks and debug APK build. Attach reports to the revision. Keep signing and publishing credentials out of pull request jobs. |
| Push to `codex` | Test the integrated revision, produce a short-lived preview APK and record SHA, version and checksum. Exercise a disposable profile on the device. |
| Owner promotion to `main` | Validate the merged SHA and stage a distinct ARM64 debug artifact with its revision and checksum. Retain it for 30 days. A future protected workflow will sign and publish production releases only after signing and distribution are configured. The current token has read-only repository access. No branch writes. |

Pin external actions to reviewed commit SHAs. Cancel obsolete verification jobs, serialize deployments and prevent an older run replacing a newer release. Use protected release environments and narrowly scoped credentials. Keep the previous successful artifact and deployment manifest. If verification fails, retain the previous deployment and report the failing revision.

## Download a staged APK

Open the repository's Actions tab, select the successful Flutter Android workflow run for the intended commit, and download the artifact. Topic branches and `codex` produce `android-debug-preview-<sha>-attempt-<n>`. An owner push to `main` produces `android-debug-release-staging-<sha>-attempt-<n>`. Each contains `tms-preview.apk`, `SHA256SUMS` and `build-info.txt`. The metadata identifies its architecture, commit, builder and debug signing.

These APKs use debug signing. Runners have separate disposable debug keys, so installing a later preview over an earlier install can fail Android's signature check. Use a disposable profile and test data. Production signing and its protected release environment are future configuration, with no signing secrets in this workflow or repository. The debug artifact staged after an owner promotion is not a signed production release or an automatic phone update.

## Delivery channels

- Android first. Give the preview and daily-use installations distinct application IDs. Use a consistent signing key for each channel and monotonically increasing version codes. Start with downloadable APKs for manual installation. For store-managed updates, configure Play Console internal testing and signed Android App Bundles. Enroll the test account and verify upgrade over populated data. Plan signing continuity before relying on a sideloaded installation. Recover via a fixed build with a higher version code and a compatible data migration.
- Web preview after browser storage, refresh, offline behavior and capability checks pass. Deploy the Flutter web output to an access-controlled HTTPS site. Revalidate the entry page, cache versioned assets, show the build revision and offer refresh when updated. Restore the previous deployment on smoke-test failure.
- Windows after desktop storage and plugin checks. Publish a versioned Windows bundle from a Windows runner. Automatic installation requires a separate signed distribution channel.

Each installation owns its local data. Add a tested user-controlled export and restore path before using real records for risky upgrades. Cross-device synchronization requires a separate identity, data transfer and conflict-resolution design.
