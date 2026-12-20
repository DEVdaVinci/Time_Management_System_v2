param(
    [Parameter(Mandatory = $true)][string]$DeviceSerial,
    [Parameter(Mandatory = $true)][string]$Aapt,
    [string]$Flutter = 'flutter'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$expectedPackage = 'com.devdavinci.time_management_system.benchmark.preview'
$apk = Join-Path $root 'build/app/outputs/flutter-apk/app-benchmark-debug.apk'
$previousFlag = $env:TMS_Q04_BENCHMARK

Push-Location $root
try {
    $env:TMS_Q04_BENCHMARK = '1'
    & $Flutter pub get --offline
    if ($LASTEXITCODE -ne 0) { throw 'Flutter dependency resolution failed.' }

    # Flutter 3.22.3 captures the package ID before building the integration
    # test and uninstalls that captured ID during cleanup. Prebuild the flavor
    # artifact and verify its ID before any command can contact the device.
    & $Flutter build apk --debug --flavor benchmark --no-pub --target integration_test/q04_device_save_test.dart
    if ($LASTEXITCODE -ne 0) { throw 'Q04 package prebuild failed.' }
    if (-not (Test-Path -LiteralPath $apk -PathType Leaf)) { throw "Missing benchmark APK: $apk" }
    $badging = & $Aapt dump badging $apk
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the Q04 APK.' }
    $package = @($badging | Where-Object { $_ -match '^package: name=' })
    if ($package.Count -ne 1 -or $package[0] -notmatch "^package: name='$([regex]::Escape($expectedPackage))'( |$)") {
        throw "Refusing device test. Expected $expectedPackage, found: $package"
    }

    & $Flutter test integration_test/q04_device_save_test.dart --flavor benchmark -d $DeviceSerial --no-pub --reporter expanded
    if ($LASTEXITCODE -ne 0) { throw 'Q04 device benchmark failed.' }
} finally {
    $env:TMS_Q04_BENCHMARK = $previousFlag
    Pop-Location
}
