<#
.SYNOPSIS
    Fetch the Android toolchain, build FitRelief and sign it. No Gradle required.

.DESCRIPTION
    Everything downloaded lands in -Base (default: .\apkbuild), which is
    git-ignored. Re-running is cheap: archives already on disk are reused.

    Safety rails:
      * -Base must resolve inside the repository; a drive root is refused, so a
        typo can never turn into a whole-disk scan.
      * every directory lookup is bounded (explicit -LiteralPath, shallow
        -Depth, -File) and fails loudly instead of silently finding nothing.
      * Python is resolved through a candidate list (python / python3 / py -3)
        rather than a bare "python", because on Windows the bare name is often
        a Microsoft Store stub or absent entirely.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\build.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Install -Adb "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe"
#>
[CmdletBinding()]
param(
    [string]$Base = "apkbuild",
    [string]$KeystorePass = "fitrelief123",
    [string]$KeyAlias = "fitrelief",
    [string]$Adb = "",         # only used with -Install; auto-detected when empty
    [switch]$Install,          # adb install -r the result
    [switch]$SkipDownload
)

$ErrorActionPreference = "Stop"

$repo = Split-Path -Parent $PSScriptRoot
$base = [System.IO.Path]::GetFullPath((Join-Path $repo $Base))

# --- guard: the build directory must live inside the repo -------------------
$driveRoot = [System.IO.Path]::GetPathRoot($base)
if ([string]::Equals($base.TrimEnd('\'), $driveRoot.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
    throw "-Base resolves to a drive root ($base); refusing to scan/expand there. Pick a subdirectory."
}
if (-not $base.StartsWith($repo, [StringComparison]::OrdinalIgnoreCase)) {
    throw "-Base must resolve inside the repository ($repo), got $base"
}

$urls = @{
    jdk  = "https://aka.ms/download-jdk/microsoft-jdk-21-windows-x64.zip"
    bt   = "https://dl.google.com/android/repository/build-tools_r34-windows.zip"
    plat = "https://dl.google.com/android/repository/platform-35_r02.zip"
}

function Get-Artifact {
    param([string]$Key, [string]$Url, [string]$Zip)
    if ((Test-Path -LiteralPath $Zip) -and (Get-Item -LiteralPath $Zip).Length -gt 1MB) {
        Write-Host "[=] $Key already downloaded" -ForegroundColor DarkGray
        return
    }
    Write-Host "[>] downloading $Key" -ForegroundColor Cyan
    & curl.exe -L --retry 3 --retry-delay 2 -o $Zip $Url
    if (-not (Test-Path -LiteralPath $Zip) -or (Get-Item -LiteralPath $Zip).Length -lt 1MB) {
        throw "download failed: $Url"
    }
}

function Expand-Fast {
    param([string]$Zip, [string]$Dst)
    if (Test-Path -LiteralPath $Dst) { return }
    Write-Host "[>] extracting $(Split-Path -Leaf $Zip)" -ForegroundColor Cyan
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($Zip, $Dst)
}

# --- resolve Python without assuming the name is "python" -------------------
function Resolve-Python {
    foreach ($cand in @("python", "python3")) {
        $cmd = Get-Command $cand -ErrorAction SilentlyContinue
        if (-not $cmd) { continue }
        $out = (& $cand --version 2>&1) -join " "
        if ($out -match "Python 3\.\d+") {
            return @{ Exe = $cand; Pre = @(); Ver = $out }
        }
    }
    $launcher = Get-Command py -ErrorAction SilentlyContinue
    if ($launcher) {
        $out = (& py -3 --version 2>&1) -join " "
        if ($out -match "Python 3\.\d+") {
            return @{ Exe = "py"; Pre = @("-3"); Ver = $out }
        }
    }
    return $null
}

# ------------------------------------------------------------------ toolchain
New-Item -ItemType Directory -Force -Path (Join-Path $base "dl") | Out-Null

if (-not $SkipDownload) {
    Get-Artifact "jdk"  $urls.jdk  (Join-Path $base "dl\jdk21.zip")
    Get-Artifact "bt"   $urls.bt   (Join-Path $base "dl\bt34.zip")
    Get-Artifact "plat" $urls.plat (Join-Path $base "dl\plat35.zip")
    Expand-Fast (Join-Path $base "dl\jdk21.zip")  (Join-Path $base "jdk")
    Expand-Fast (Join-Path $base "dl\bt34.zip")   (Join-Path $base "bt")
    Expand-Fast (Join-Path $base "dl\plat35.zip") (Join-Path $base "plat")
}

# --- locate the three pieces, with explicit bounds --------------------------
$jdkDir = Join-Path $base "jdk"
if (-not (Test-Path -LiteralPath $jdkDir)) { throw "JDK not extracted: $jdkDir is missing (drop -SkipDownload)" }
$jdkHome = @(Get-ChildItem -LiteralPath $jdkDir -Directory -Depth 1 -ErrorAction SilentlyContinue |
             Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "bin\javac.exe") } |
             Select-Object -First 1)
if (-not $jdkHome) { throw "no JDK with bin\javac.exe under $jdkDir" }
$jdk = $jdkHome[0].FullName

$btDir = Join-Path $base "bt"
if (-not (Test-Path -LiteralPath $btDir)) { throw "build-tools not extracted: $btDir is missing" }
$btHome = @(Get-ChildItem -LiteralPath $btDir -Directory -Depth 1 -ErrorAction SilentlyContinue |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "aapt2.exe") } |
            Select-Object -First 1)
if (-not $btHome) { throw "no build-tools with aapt2.exe under $btDir" }
$bt = $btHome[0].FullName

$platDir = Join-Path $base "plat"
if (-not (Test-Path -LiteralPath $platDir)) { throw "platform not extracted: $platDir is missing" }
$jarHit = @(Get-ChildItem -LiteralPath $platDir -Recurse -Depth 3 -Filter android.jar -File -ErrorAction SilentlyContinue |
            Select-Object -First 1)
if (-not $jarHit) { throw "android.jar not found under $platDir" }
$ajar = $jarHit[0].FullName

$env:JAVA_HOME = $jdk
$env:PATH = "$jdk\bin;$env:PATH"

$out      = Join-Path $base "build"
$api      = Join-Path $out "api"
$mod      = Join-Path $out "mod"
$dex      = Join-Path $out "dex"
$keystore = Join-Path $out "fitrelief.jks"
$apk      = Join-Path $out "FitRelief.apk"

Remove-Item -LiteralPath $api, $mod, $dex -Recurse -Force -ErrorAction SilentlyContinue
foreach ($d in @($out, $api, $mod, $dex)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }

Write-Host "`n[jdk ] $jdk"  -ForegroundColor DarkGray
Write-Host "[bt  ] $bt"      -ForegroundColor DarkGray
Write-Host "[ajar] $ajar`n"  -ForegroundColor DarkGray

# ------------------------------------------------------------------- compile
Write-Host "[1/6] compiling Xposed API stubs" -ForegroundColor Cyan
$stubDir = Join-Path $repo "module\stubs"
if (-not (Test-Path -LiteralPath $stubDir)) { throw "stub sources missing: $stubDir" }
$stubs = @(Get-ChildItem -LiteralPath $stubDir -Recurse -Depth 6 -Filter *.java -File | ForEach-Object FullName)
if ($stubs.Count -eq 0) { throw "no .java files under $stubDir" }
& "$jdk\bin\javac.exe" -encoding UTF-8 -nowarn -source 11 -target 11 -classpath $ajar -d $api $stubs
if ($LASTEXITCODE -ne 0) { throw "stub compilation failed" }

Write-Host "[2/6] compiling module" -ForegroundColor Cyan
$hookSrc = Join-Path $repo "module\src\com\mumu\fitrelief\Hook.java"
if (-not (Test-Path -LiteralPath $hookSrc)) { throw "module source missing: $hookSrc" }
& "$jdk\bin\javac.exe" -encoding UTF-8 -nowarn -source 11 -target 11 `
    -classpath "$ajar;$api" -d $mod $hookSrc
if ($LASTEXITCODE -ne 0) { throw "module compilation failed" }

Write-Host "[3/6] dexing" -ForegroundColor Cyan
$classes = @(Get-ChildItem -LiteralPath $mod -Recurse -Depth 8 -Filter *.class -File | ForEach-Object FullName)
if ($classes.Count -eq 0) { throw "javac produced no .class files in $mod" }
& "$bt\d8.bat" --release --min-api 29 --lib $ajar --output $dex $classes
if ($LASTEXITCODE -ne 0) { throw "d8 failed" }
if (-not (Test-Path -LiteralPath (Join-Path $dex "classes.dex"))) { throw "d8 produced no classes.dex" }

Write-Host "[4/6] linking manifest skeleton" -ForegroundColor Cyan
$skeleton = Join-Path $out "base.apk"
$manifest = Join-Path $repo "module\AndroidManifest.xml"
if (-not (Test-Path -LiteralPath $manifest)) { throw "manifest missing: $manifest" }
& "$bt\aapt2.exe" link -o $skeleton -I $ajar --manifest $manifest `
    --min-sdk-version 29 --target-sdk-version 34
if ($LASTEXITCODE -ne 0) { throw "aapt2 link failed" }

Write-Host "[5/6] packing dex + xposed_init" -ForegroundColor Cyan
$py = Resolve-Python
if (-not $py) {
    throw "no Python 3 found (tried python, python3, py -3). Install it, e.g. 'winget install Python.Python.3.12'. Note that on Windows the 'python3' command is often a Microsoft Store stub that does nothing."
}
Write-Host ("      python: " + $py.Ver) -ForegroundColor DarkGray
Push-Location $repo
try {
    $pyArgs = @()
    $pyArgs += $py.Pre
    $pyArgs += @("tools\add_dex.py", "--base", $base)
    & $py.Exe @pyArgs
    if ($LASTEXITCODE -ne 0) { throw "add_dex.py failed" }
} finally { Pop-Location }

Write-Host "[6/6] aligning and signing" -ForegroundColor Cyan
$unsigned = Join-Path $out "unsigned.apk"
$aligned  = Join-Path $out "aligned.apk"
& "$bt\zipalign.exe" -f -p 4 $unsigned $aligned
if ($LASTEXITCODE -ne 0) { throw "zipalign failed - did add_dex.py actually run?" }

if (-not (Test-Path -LiteralPath $keystore)) {
    Write-Host "      generating debug keystore" -ForegroundColor DarkGray
    & "$jdk\bin\keytool.exe" -genkeypair -keystore $keystore -alias $KeyAlias `
        -keyalg RSA -keysize 2048 -validity 10000 `
        -storepass $KeystorePass -keypass $KeystorePass `
        -dname "CN=FitRelief,OU=Local,O=Local,L=Local,ST=Local,C=CN" -noprompt
    if ($LASTEXITCODE -ne 0) { throw "keytool failed" }
}

& "$bt\apksigner.bat" sign --ks $keystore --ks-key-alias $KeyAlias `
    --ks-pass "pass:$KeystorePass" --key-pass "pass:$KeystorePass" `
    --out $apk $aligned
if ($LASTEXITCODE -ne 0) { throw "apksigner failed" }

$size = [math]::Round((Get-Item -LiteralPath $apk).Length / 1KB, 1)
Write-Host "`n[ok] $apk ($size KB)" -ForegroundColor Green

if ($Install) {
    if (-not $Adb) {
        $cands = @($env:ADB,
                   (Get-Command adb -ErrorAction SilentlyContinue).Source,
                   "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe",
                   "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe") | Where-Object { $_ }
        foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { $Adb = $c; break } }
    }
    if (-not $Adb -or -not (Test-Path -LiteralPath $Adb)) { throw "-Install needs adb: pass -Adb or put it on PATH" }
    Write-Host "[>] $Adb install -r" -ForegroundColor Cyan
    & $Adb install -r $apk
    Write-Host "[!] full reboot required before the module can inject" -ForegroundColor Yellow
}
