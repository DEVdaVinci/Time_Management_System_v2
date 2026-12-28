# Android 13 preview smoke. Use a disposable, stock English Pixel 3a profile only.
# Start with: emulator -avd Pixel_3a_API_33_x86_64 -port 5580 -read-only -no-snapshot -no-window -no-audio -no-boot-anim
# -RecoverSystemUi restarts a hung System UI on this disposable profile only.
# Resume the synthetic session after an emulator startup warning with -Installed
# (SHA-256 checked). -Stage Edit, Finish, Timeline, Day, Block or Today accepts
# -Example with the generated name. Finish and Timeline use -CorrectedMinute
# as the verified 12-hour hour * 60 + minute. Use the fresh profile by default.
# Run: ./scripts/day-preview-smoke.ps1 -Apk ./artifacts/tms-preview.apk
# Close the temporary profile with adb -s emulator-5580 emu kill after testing.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Apk,
    [switch]$Installed,
    [switch]$RecoverSystemUi,
    [ValidateSet('Capture','Edit','Finish','Timeline','Day','Block','Today')][string]$Stage = 'Capture',
    [int]$CorrectedMinute = -1,
    [ValidatePattern('^D[a-z0-9]{4,12}$')][string]$Example,
    [string]$Sdk = (Join-Path $env:USERPROFILE 'AppData/Local/Android/Sdk'),
    [string]$Avd = 'Pixel_3a_API_33_x86_64'
)
$ErrorActionPreference = 'Stop'
$script:recovered = $false
$adb = Join-Path $Sdk 'platform-tools/adb.exe'
$package = 'com.devdavinci.time_management_system.preview'
$serial = 'emulator-5580'
$watch = [Diagnostics.Stopwatch]::StartNew()
$sample = "Demo$([guid]::NewGuid().ToString('N').Substring(0,6))"
if ($Example) { $sample = $Example }
if ($Stage -ne 'Capture' -and (!$Installed -or !$Example)) { throw 'Resume only with the installed preview and synthetic example.' }
$block = "Plan$sample"

function Invoke-PreviewAdb {
    $answer = & $adb -s $serial @args
    if ($LASTEXITCODE) { throw "ADB operation failed on $serial ($($args[0]))" }
    $answer
}
function Show-Check([string]$message) {
    Write-Output "PASS $([int]$watch.Elapsed.TotalSeconds)s  $message"
}
function Read-View([switch]$Launching) {
    $dump = (Invoke-PreviewAdb exec-out uiautomator dump /dev/tty) -join ''
    $start = $dump.IndexOf('<hierarchy')
    $end = $dump.LastIndexOf('</hierarchy>')
    if ($start -lt 0 -or $end -lt $start) { return }
    $xml = [xml]$dump.Substring($start, $end-$start+12)
    # A cold boot on the stock English API 33 image can stall System UI.
    # Wait can immediately re-open the same warning. With explicit recovery
    # enabled, let the disposable AVD relaunch only its own System UI.
    if ($Launching -and $RecoverSystemUi -and !$script:recovered -and $xml.SelectSingleNode("//node[@package='android' and @text=`"System UI isn't responding`"]")) {
        $closeUi = $xml.SelectSingleNode("//node[@package='android' and @text='Close app' and @clickable='true']")
        if ($closeUi -and $closeUi.GetAttribute('bounds') -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
            $x = [int](([int]$Matches[1] + [int]$Matches[3]) / 2)
            $y = [int](([int]$Matches[2] + [int]$Matches[4]) / 2)
            $script:recovered = $true
            Write-Verbose 'Restarting unresponsive System UI on the disposable AVD.'
            $null = Invoke-PreviewAdb shell input tap $x $y
            Start-Sleep -Seconds 2
            return
        }
    }
    foreach ($node in $xml.SelectNodes('//node')) {
        $label = $node.GetAttribute('content-desc') + $node.GetAttribute('text')
        if (!$label) { $label = $node.GetAttribute('hint') }
        if (!$label -and $node.GetAttribute('class') -eq 'android.widget.EditText') { $label = '<empty>' }
        if (!$label -and $node.GetAttribute('class') -eq 'android.widget.Button') { $label = '<icon>' }
        if (!$label -or $node.GetAttribute('package') -ne $package) { continue }
        if ($node.GetAttribute('bounds') -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
            [PSCustomObject]@{
                Text = $label
                X = [int](([int]$Matches[1] + [int]$Matches[3]) / 2)
                Y = [int](([int]$Matches[2] + [int]$Matches[4]) / 2)
                Editable = $node.GetAttribute('class') -eq 'android.widget.EditText'
            }
        }
    }
}
function Find-Label([string]$pattern, [switch]$Launching) {
    $attempts = if ($Launching) { 12 } else { 4 }
    for ($try = 0; $try -lt $attempts; $try++) {
        $script:view = @(Read-View -Launching:$Launching)
        $node = $script:view | Where-Object { ($_.Text -replace '\r?\n',' | ') -match $pattern } | Select-Object -Last 1
        if ($node) { return $node }
        Start-Sleep -Milliseconds 500
    }
    # Restrict debug hints to labels from this synthetic preview.
    $labels = ($script:view.Text | Select-Object -Last 12) -join ', '
    throw "Could not find $pattern in the preview. Visible labels: $labels"
}
function Tap-Label([string]$pattern, [switch]$Launching) {
    $node = Find-Label $pattern -Launching:$Launching
    Write-Verbose "Tap $pattern $($node.X),$($node.Y)"
    Invoke-PreviewAdb shell input tap $node.X $node.Y
    Start-Sleep -Milliseconds 600
}
function Write-Example([string]$name) {
    foreach ($key in $name.ToCharArray()) {
        Invoke-PreviewAdb shell input text "$key"
        Start-Sleep -Milliseconds 190
    }
    Start-Sleep -Milliseconds 500
    if (Invoke-PreviewAdb shell dumpsys input_method | Select-String 'mInputShown=true') {
        Invoke-PreviewAdb shell input keyevent 4
    }
    Start-Sleep -Milliseconds 600
}
function Read-Time {
    $pair = @($script:view | Where-Object { $_.Editable -and $_.Text -match '^\d{1,2}$' } | Select-Object -First 2)
    if ($pair.Count -ne 2) { throw 'Expected editable hour and minute fields.' }
    [int]$pair[0].Text * 60 + [int]$pair[1].Text
}
function Preview-Log {
    if ($Stage -ne 'Timeline') {
        if ($Stage -eq 'Capture') {
            $entry = Find-Label '^(Log( \||$)|Quick capture$)' -Launching
            if ($entry.Text -ne 'Quick capture') { Tap-Label '^Log( \||$)' -Launching }
            Tap-Label '^Quick capture$' -Launching
            $null = Find-Label '^Quick capture$'
            Write-Example $sample
            Tap-Label '^Start$'
            $null = Find-Label "^End $sample$"
            Tap-Label "^$sample( \||$)"
        }
        if ($Stage -ne 'Finish') {
            $null = Find-Label '^Finish activity$'
            $at = Read-Time
            $minute = @($script:view | Where-Object { $_.Editable -and $_.Text -match '^\d{1,2}$' })[1]
            # Flutter time arrows are adjacent to the numeric input on this AVD.
            Invoke-PreviewAdb shell input tap $minute.X ($minute.Y + 143)
            Start-Sleep -Milliseconds 750
            $null = Find-Label '^Finish activity$'
            if (($at - (Read-Time) + 720) % 720 -ne 1) { throw 'Minute step did not change the start.' }
            Tap-Label '^Save$'
            Tap-Label "^$sample( \||$)"
            $null = Find-Label '^Finish activity$'
            $earlier = Read-Time
            if (($at - $earlier + 720) % 720 -ne 1) { throw 'Start correction did not persist.' }
            Show-Check 'Changed the start by one minute, saved, reopened, and confirmed it was still running.'
            Tap-Label '^Cancel$'
            Tap-Label "^End $sample$"
        } else {
            if ($CorrectedMinute -lt 0) { throw 'Provide a verified corrected time.' }
            $earlier = $CorrectedMinute
        }
        Tap-Label '^End selected$'
        $null = Find-Label 'Nothing is running'
        Swipe-Up
    } else { $earlier = $CorrectedMinute }
    Tap-Label "^$sample( \||$)"
    $null = Find-Label '^End$'
    if ((Read-Time) -ne $earlier) { throw 'Finalization lost the corrected start.' }
    Tap-Label '^Cancel$'
    Show-Check 'Reopened the completed timeline item and verified its corrected start and end controls.'
}
function Swipe-Up {
    Invoke-PreviewAdb shell input swipe 560 1640 560 877 550
    Start-Sleep -Milliseconds 750
}
function Preview-Day {
    if ($Stage -ne 'Today') {
        if ($Stage -ne 'Block') {
            Tap-Label '^Calendar( \||$)'
            Tap-Label '^Build day$'
            Tap-Label '^Add block$'
        }
        Tap-Label '^(Block name|<empty>)$'
        Write-Example $block
        # The default 09:00 block should cover the present time. On an earlier
        # clock, choose midnight through the Material clock picker instead.
        if ([int](Invoke-PreviewAdb shell date +%H) -lt 9) {
            Tap-Label 'Earliest start'
            Tap-Label '^12( hours?)?$'
            Tap-Label '^OK$'
        }
        Tap-Label '^(60|Duration \(min\))$'
        Invoke-PreviewAdb shell input keyevent 123 67 67
        Write-Example '900'
        Tap-Label '^Add group$'
        Swipe-Up
        Tap-Label '^Add items$'
        Tap-Label "^$sample( \||$)"
        Tap-Label '^Add \(1\)$'
        Tap-Label '^Done$'
        Tap-Label '^Preview day$'
        $null = Find-Label '900 min'
        Tap-Label '^Apply day$'
        Tap-Label '^Today \| Tab 1'
    }
    $null = Find-Label "^Plan.*min left"
    # The first lines of a Ready card may be visible while the play and
    # menu buttons are still below the navigation bar. Re-read after a swipe.
    for ($pass = 0; $pass -lt 2; $pass++) {
        $card = $script:view | Where-Object { $_.Text -match "$sample[\s\S]*Ready" } | Select-Object -Last 1
        if ($card) {
            $buttons = @($script:view | Where-Object {
                $_.Text -in '<icon>','Start activity','Show menu' -and
                    [math]::Abs($_.Y - $card.Y) -lt 100
            } | Sort-Object X)
            if ($buttons.Count -eq 2) { break }
        }
        if ($pass -eq 1) { throw 'Expected the scheduled item with play and menu controls in view.' }
        Swipe-Up
        $null = Find-Label "$sample.*Ready"
    }
    Show-Check 'Applied a named block and saw the same object ready in Today.'
    Invoke-PreviewAdb shell input tap $buttons[0].X $buttons[0].Y
    Tap-Label '^Start$'
    Tap-Label '^Log( \||$)'
    $null = Find-Label "^End $sample$"
    Show-Check 'Started the scheduled object from Today and verified its running log.'
}

# Reject arbitrary hardware, snapshots, occupied profiles and production APKs.
$Apk = (Get-Item -LiteralPath $Apk -ErrorAction Stop).FullName
$aapt = Get-ChildItem -LiteralPath (Join-Path $Sdk 'build-tools') -Directory |
    Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'aapt.exe' } |
    Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (!$aapt) { throw 'Install Android build-tools to validate the preview APK.' }
$header = & $aapt dump badging $Apk | Select-String '^package: name='
if ($LASTEXITCODE -ne 0 -or $header.Line -notmatch "^package: name='$([regex]::Escape($package))' ") {
    throw "Use the debug preview APK for $package."
}
$machine = Get-CimInstance Win32_Process -Filter "Name like 'qemu-system%'" | Where-Object {
    $_.CommandLine -match '(^|\s)-port\s+5580(\s|$)' -and $_.CommandLine -match '(^|\s)-read-only(\s|$)'
}
if (@($machine).Count -ne 1 -or @(Invoke-PreviewAdb emu avd name)[0].Trim() -ne $Avd) {
    throw 'Start an isolated read-only emulator at port 5580.'
}
if ((Invoke-PreviewAdb shell getprop sys.boot_completed).Trim() -ne '1') { throw 'Wait for the test profile to boot.' }
if ($Installed) {
    # Retry a cold start only when the installed preview is the exact specified APK.
    $path = (Invoke-PreviewAdb shell pm path $package) -replace '^package:', ''
    if ($path -notmatch '^/data/app/[^ ]+/base\.apk$') { throw 'Expected installed preview APK.' }
    $digest = ((Invoke-PreviewAdb shell sha256sum $path) -split '\s+')[0]
    if ($digest -ne (Get-FileHash -LiteralPath $Apk).Hash) { throw 'Preview hash mismatch.' }
} else {
    if (Invoke-PreviewAdb shell pm list packages $package) { throw 'Use a fresh read-only AVD without a preview installation.' }
    Invoke-PreviewAdb install $Apk
}
if ($Stage -eq 'Capture') {
    $null = Invoke-PreviewAdb shell am start -W -n "$package/com.devdavinci.time_management_system.MainActivity"
}
if ($Stage -notin 'Day','Block','Today') { Preview-Log }
Preview-Day
