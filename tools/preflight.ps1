<#
.SYNOPSIS
    Preflight / self-check for a run-tool deployment.

.DESCRIPTION
    Verifies, in order, that the build host, the emulator, the root stack and the
    module are all in the state the docs claim. Every check prints PASS / WARN /
    FAIL; the script exits 1 if anything is FAIL.

    Nothing here scans the whole disk: adb is looked up in a fixed candidate
    list plus PATH, and every device-side path is an absolute constant.

.PARAMETER Adb
    Path to adb. Auto-detected when omitted (env ADB -> PATH -> known MuMu and
    SDK locations).

.PARAMETER Serial
    adb serial to use. Default 127.0.0.1:7555 (MuMu's default adb port).

.PARAMETER Target
    Package the module is supposed to hook. Default com.eg.android.AlipayGphone.

.PARAMETER Module
    Package name of the module. Default com.mumu.fitrelief.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\preflight.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\preflight.ps1 -Serial emulator-5554
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Adb = "",
    [string]$Serial = "127.0.0.1:7555",
    [string]$Target = "com.eg.android.AlipayGphone",
    [string]$Module = "com.mumu.fitrelief"
)

$ErrorActionPreference = "Continue"

$script:fail = 0
$script:warn = 0

function Pass { param([string]$Msg) Write-Host ("  [PASS] " + $Msg) -ForegroundColor Green }
function Warn { param([string]$Msg) Write-Host ("  [WARN] " + $Msg) -ForegroundColor Yellow; $script:warn++ }
function Fail { param([string]$Msg) Write-Host ("  [FAIL] " + $Msg) -ForegroundColor Red;    $script:fail++ }
function Info { param([string]$Msg) Write-Host ("         " + $Msg) -ForegroundColor DarkGray }
function Head { param([string]$Msg) Write-Host ("`n" + $Msg) -ForegroundColor Cyan }

# ---------------------------------------------------------------------------
# 1. build host
# ---------------------------------------------------------------------------
Head "1. build host"

$git = (Get-Command git -ErrorAction SilentlyContinue).Source
if ($git) {
    $gv = (& git --version 2>&1) -join " "
    Pass "git: $gv"
    Info $git
} else {
    Warn "git not on PATH - only needed to clone; you can also download the ZIP"
}

$py = $null
foreach ($cand in @("python", "python3")) {
    $p = (Get-Command $cand -ErrorAction SilentlyContinue)
    if ($p) {
        $v = (& $cand --version 2>&1) -join " "
        if ($v -match "Python 3\.(\d+)") { $py = $cand; Pass "python: $v"; Info $p.Source; break }
    }
}
if (-not $py) {
    $pyLauncher = (Get-Command py -ErrorAction SilentlyContinue)
    if ($pyLauncher) {
        $v = (& py -3 --version 2>&1) -join " "
        if ($v -match "Python 3") { $py = "py -3"; Pass "python: $v (via py launcher)"; Info $pyLauncher.Source }
    }
}
if (-not $py) {
    Fail "no Python 3 found - tools/add_dex.py needs it (winget install Python.Python.3.12)"
    Info "on Windows the 'python3' alias is often a Microsoft Store stub; prefer 'python' or 'py -3'"
}

$jdk = (Get-Command javac -ErrorAction SilentlyContinue)
if ($jdk) {
    Pass ("javac on PATH: " + ((& javac -version 2>&1) -join " "))
} else {
    Warn "javac not on PATH - fine, tools/build.ps1 downloads its own JDK into apkbuild\jdk"
}

# ---------------------------------------------------------------------------
# 2. adb + device
# ---------------------------------------------------------------------------
Head "2. adb and device"

$adbCandidates = @()
if ($Adb) { $adbCandidates += $Adb }
if ($env:ADB) { $adbCandidates += $env:ADB }
$adbOnPath = (Get-Command adb -ErrorAction SilentlyContinue).Source
if ($adbOnPath) { $adbCandidates += $adbOnPath }
$adbCandidates += @(
    "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe",
    "C:\Program Files\Netease\MuMuPlayer-12.0\shell\adb.exe",
    "C:\Program Files\Netease\MuMu Player 12\shell\adb.exe",
    "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
) | Where-Object { $_ }

foreach ($cand in $adbCandidates) {
    if (Test-Path -LiteralPath $cand) { $Adb = $cand; break }
}

if (-not $Adb -or -not (Test-Path -LiteralPath $Adb)) {
    Fail "adb not found - set -Adb, or install platform-tools, or use the copy that ships with MuMu"
    Write-Host ("`nRESULT: FAIL ($script:fail failures, $script:warn warnings)") -ForegroundColor Red
    exit 1
}
Pass "adb: $Adb"

& $Adb connect $Serial 2>&1 | Out-Null
Start-Sleep -Seconds 2
$devices = (& $Adb devices 2>&1) -join "`n"
if ($devices -match [regex]::Escape($Serial) + "\s+device") {
    Pass "device online: $Serial"
} else {
    Fail "device not online: $Serial"
    Info ($devices.Trim())
    Write-Host ("`nRESULT: FAIL ($script:fail failures, $script:warn warnings)") -ForegroundColor Red
    exit 1
}

$uid = (& $Adb -s $Serial shell id 2>&1) -join " "
if ($uid -match "uid=0") {
    Pass "adb shell is root"
} else {
    Warn "adb shell is not root - run 'adb root' (MuMu: enable ROOT in settings first)"
    Info ($uid.Trim())
}

$boot = (& $Adb -s $Serial shell getprop sys.boot_completed 2>&1) -join ""
if ($boot.Trim() -eq "1") { Pass "sys.boot_completed = 1" } else { Fail "system not finished booting" }

$prop = { param($k) ((& $Adb -s $Serial shell getprop $k 2>&1) -join "").Trim() }
Info ("android " + (& $prop "ro.build.version.release") + " / sdk " + (& $prop "ro.build.version.sdk") + " / abi " + (& $prop "ro.product.cpu.abi"))

# ---------------------------------------------------------------------------
# 3. root stack and hook framework
# ---------------------------------------------------------------------------
Head "3. root stack and hook framework"

$pkgs = (& $Adb -s $Serial shell pm list packages 2>&1) -join "`n"

if ($pkgs -match "package:me\.weishu\.kernelsu") { Pass "KernelSU present" }
elseif ($pkgs -match "package:com\.topjohnwu\.magisk") { Pass "Magisk present" }
else { Fail "no root manager found (KernelSU or Magisk)" }

$modules = (& $Adb -s $Serial shell "ls /data/adb/modules 2>/dev/null" 2>&1) -join "`n"
if ($modules -match "zygisksu") { Pass "Zygisk Next module present" } else { Fail "Zygisk Next not found in /data/adb/modules" }
if ($modules -match "zygisk_vector") { Pass "Vector module present" } else { Fail "Vector not found in /data/adb/modules" }

$vectord = (& $Adb -s $Serial shell "ps -A -o PID,ARGS 2>/dev/null | grep vectord | grep -v grep" 2>&1) -join " "
if ($vectord.Trim()) { Pass ("vectord running: " + $vectord.Trim()) } else { Fail "vectord is not running - framework cannot inject" }

$cli = (& $Adb -s $Serial shell "test -x /data/adb/lspd/cli && echo yes" 2>&1) -join ""
if ($cli.Trim() -eq "yes") {
    $ver = (& $Adb -s $Serial shell "sh /data/adb/lspd/cli status 2>/dev/null" 2>&1) -join "`n"
    if ($ver -match "Framework Version:\s*(\S+)") { Pass ("framework version: " + $Matches[1]) }
    else { Warn "could not read framework status" }
} else { Fail "/data/adb/lspd/cli missing - is Vector properly installed?" }

# ---------------------------------------------------------------------------
# 4. users (multi-user / clone profiles)
# ---------------------------------------------------------------------------
Head "4. users"

$usersOut = (& $Adb -s $Serial shell "pm list users" 2>&1) -join "`n"
$userIds = [regex]::Matches($usersOut, "UserInfo\{(\d+):") | ForEach-Object { $_.Groups[1].Value }
if ($userIds) {
    Pass ("users: " + ($userIds -join ", "))
    foreach ($u in $userIds) {
        $hasTarget = (& $Adb -s $Serial shell "pm list packages --user $u 2>/dev/null | grep -c $Target" 2>&1) -join ""
        if ($hasTarget.Trim() -eq "1") { Info "user $u has $Target" } else { Info "user $u does NOT have $Target" }
    }
} else { Warn "could not enumerate users" }

# ---------------------------------------------------------------------------
# 5. the module
# ---------------------------------------------------------------------------
Head "5. module: $Module"

if ($pkgs -match ("package:" + [regex]::Escape($Module))) { Pass "$Module installed for user 0" }
else { Fail "$Module not installed - run tools\build.ps1 then adb install -r" }

$scopeOut = (& $Adb -s $Serial shell "sh /data/adb/lspd/cli scope ls $Module 2>/dev/null" 2>&1) -join "`n"
if ($scopeOut -match [regex]::Escape($Target)) {
    $rows = [regex]::Matches($scopeOut, [regex]::Escape($Target) + "\s+(\d+)") | ForEach-Object { $_.Groups[1].Value }
    Pass ("scope contains $Target (users: " + ($rows -join ", ") + ")")
    foreach ($u in $rows) {
        if ($u -ne "0") {
            $inUser = (& $Adb -s $Serial shell "pm list packages --user $u 2>/dev/null | grep -c $Module" 2>&1) -join ""
            if ($inUser.Trim() -eq "1") { Pass "module also installed for user $u (required by the holders gate)" }
            else { Fail "scope names user $u but the module is not installed there - scope row will be dropped (see docs/MULTIUSER.md)" }
        }
    }
} else { Fail "scope does not contain $Target - enable it in the manager, or use 'cli scope add'" }

# ---------------------------------------------------------------------------
# 6. live behaviour
# ---------------------------------------------------------------------------
Head "6. live behaviour"

& $Adb -s $Serial shell "logcat -c" 2>&1 | Out-Null
& $Adb -s $Serial shell "am force-stop $Target" 2>&1 | Out-Null
& $Adb -s $Serial shell "am start -n $Target/$Target.AlipayLogin" 2>&1 | Out-Null
Start-Sleep -Seconds 18
$log = (& $Adb -s $Serial shell "logcat -d -s FitRelief 2>/dev/null" 2>&1) -join "`n"
$loads = ([regex]::Matches($log, "loading into")).Count
if ($loads -gt 0) { Pass ("module loaded into $loads process(es)") } else { Fail "module did not log 'loading into' - check that it is enabled and the device was rebooted after install" }

if ($log -match "hooks installed") { Pass "hooks installed" } else { Warn "no 'hooks installed' line yet" }
if ($log -match "pedometer hooked") { Pass "pedometer SDK hooks present" } else { Warn "pedometer hooks missing (class names may have changed in a new Alipay build)" }

$granted = (& $Adb -s $Serial shell "dumpsys package $Target | grep -c 'ACTIVITY_RECOGNITION: granted=true'" 2>&1) -join ""
if ($granted.Trim() -match "^\d+$" -and [int]$granted.Trim() -gt 0) { Pass "ACTIVITY_RECOGNITION granted" }
else { Fail "ACTIVITY_RECOGNITION not granted - run scripts/90-mumu-fitness-grant.sh" }

$watchdog = (& $Adb -s $Serial shell "pgrep -f 90-mumu-fitness | wc -l" 2>&1) -join ""
if ($watchdog.Trim() -match "^\d+$" -and [int]$watchdog.Trim() -gt 0) { Pass "permission watchdog running" }
else { Warn "watchdog not running - permissions will not be re-asserted after a manual revoke" }

# ---------------------------------------------------------------------------
Head "summary"
if ($script:fail -eq 0 -and $script:warn -eq 0) {
    Write-Host ("RESULT: PASS (0 failures, 0 warnings)") -ForegroundColor Green
    exit 0
} elseif ($script:fail -eq 0) {
    Write-Host ("RESULT: PASS with $script:warn warning(s)") -ForegroundColor Yellow
    exit 0
} else {
    Write-Host ("RESULT: FAIL ($script:fail failures, $script:warn warnings)") -ForegroundColor Red
    exit 1
}
