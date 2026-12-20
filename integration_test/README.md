# Android device save benchmark (Q04)

With Flutter 3.22.3 and a connected Android test device, run the guarded wrapper from PowerShell in the repository root. Supply the path to the installed Android SDK's `aapt.exe` and your device serial. Specify `-Flutter` if Flutter is not on your PATH.

```powershell
.\scripts\q04-device-test.ps1 -DeviceSerial DEVICE_SERIAL -Aapt 'C:\Android\sdk\build-tools\35.0.0\aapt.exe' -Flutter 'C:\src\flutter\bin\flutter.bat'
```

Use the wrapper for every physical-device benchmark invocation. Flutter's integration test runner automatically uninstalls its captured application ID during cleanup. The wrapper enables an isolated build variant, prebuilds its separate APK and verifies the application ID `com.devdavinci.time_management_system.benchmark.preview` before starting the device test. The standard `.preview` and release application IDs and their data are unaffected. The harness creates and removes only its randomly named fixture SQLite database.

The fixture contains 1,000 tasks and 10,000 Daily Activity Log entries. It runs 10 task edits and 10 exact log edits through the actual `PilotHome` widgets and measures wall-clock elapsed time from the final save/confirmation tap until the updated list row is rendered and hit-testable. Data entry, earlier date/time choices and fixture setup are outside the measured interval. The pass threshold is at least 19 of 20 trials within one second. Individual microsecond timings, median, p95 and maximum are printed in the test output.

The test exercises the database, change notifications, refresh, layout and widget-frame visibility on the target device. It uses the daily UI within a test shell, with no background alarm or device speech coordinators. It uses injected Flutter taps and debug-mode frames; interpreting its result as physical touchscreen input or display latency would require external instrumentation.
