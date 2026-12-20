# Android device save benchmark (Q04)

With Flutter 3.22.3 and a connected Android test device, run from the repository root:

```sh
flutter pub get --offline
flutter test integration_test/q04_device_save_test.dart -d DEVICE_SERIAL --no-pub --reporter expanded
```

The Flutter test runner installs the debug preview build. Use a test device and reinstall the normal preview when finished. The harness creates and removes only its randomly named fixture SQLite database and never opens the regular application database.

The fixture contains 1,000 tasks and 10,000 Daily Activity Log entries. It runs 10 task edits and 10 exact log edits through the actual `PilotHome` widgets and measures wall-clock elapsed time from the final save/confirmation tap until the updated list row is rendered and hit-testable. Data entry, earlier date/time choices and fixture setup are outside the measured interval. The pass threshold is at least 19 of 20 trials within one second. Individual microsecond timings, median, p95 and maximum are printed in the test output.

The test exercises the database, change notifications, refresh, layout and widget-frame visibility on the target device. It uses the daily UI within a test shell, with no background alarm or device speech coordinators. It uses injected Flutter taps and debug-mode frames; interpreting its result as physical touchscreen input or display latency would require external instrumentation.
