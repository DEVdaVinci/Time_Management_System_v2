# Time Management System

A personal, offline-first Flutter application for planning work, maintaining
focus, recording actual activities, and returning from breaks on time.

The current development target is Android. The preview stores information
locally in SQLite. The main workflows are Today, Tasks, Calendar, Activity
Log, Life Plan, Goals, reusable Activities, Focus Lists, templates and
configurable alarms, check-ins and voice commands.

## Development

The integration branch is `codex`. Follow [AGENTS.md](AGENTS.md) for topic
branches and [DELIVERY.md](DELIVERY.md) for the build and release process.
Flutter 3.22.3 and the Android SDK 35 toolchain are the pilot baseline.

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter build apk --debug
```

The Docker builder runs the same checks and stages an APK with build
metadata and a checksum.

```sh
docker build --platform linux/amd64 --tag tms-android:ci .
docker run --rm --platform linux/amd64 -v "$PWD:/workspace" tms-android:ci
```

On Android, allow notification and exact-alarm permissions in Device
permissions and enable microphone access only if using voice input.
Offline speech requires an installed compatible on-device recognizer
and local synthesis voice. The app shows capability status and provides
typed input. Deep idle may delay intermediate alarms. The preview
application ID ends in `.preview`.
