#Requires -Version 5.1
<#
.SYNOPSIS
    Find on-screen text with Windows OCR and print tap coordinates.

.DESCRIPTION
    The mini program renders through Alipay's own engine, so `uiautomator dump`
    sees only the container - no per-widget bounds. Guessing coordinates from a
    screenshot is off by 30-70 device pixels in practice, which is more than
    enough to hit an ad instead of the button (measured on the 「去打卡」 page:
    the 开始 button OCRs at (557,1613) while eyeballing gave (551,1540)).

    This wraps Windows.Media.Ocr: optionally screenshot the device, recognise
    Chinese, normalise whitespace, and print the centre of every matching line
    in device pixels - exactly what `adb shell input tap X Y` wants.

    Must run under Windows PowerShell 5.1 (powershell.exe). PowerShell 7 cannot
    call WinRT without the Microsoft.Windows.SDK.NET projection assembly.

.PARAMETER Image
    Path to a PNG. Ignored when -Pull is given.

.PARAMETER Find
    Text to look for (case-insensitive, whitespace-insensitive). Omit to list
    everything OCR found, which is the fastest way to discover what a screen
    actually says.

.PARAMETER Pull
    Take a fresh screenshot with adb first (screencap + pull).

.PARAMETER Adb
    Path to adb. Auto-detected when -Pull is used and this is empty.

.PARAMETER Serial
    adb serial. Default 127.0.0.1:7555.

.PARAMETER All
    Print every OCR line, not just matches.

.EXAMPLE
    .\tools\ocr-find.ps1 -Image shots\run3.png -Find 开始

.EXAMPLE
    .\tools\ocr-find.ps1 -Pull -Find "关闭弹窗，去打卡" -Adb "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe"

.EXAMPLE
    .\tools\ocr-find.ps1 -Pull -All
#>
[CmdletBinding(DefaultParameterSetName = "Image")]
param(
    [Parameter(ParameterSetName = "Image", Mandatory = $true, Position = 0)]
    [string]$Image,

    [Parameter(ParameterSetName = "Pull", Mandatory = $true)]
    [switch]$Pull,

    [Parameter(Position = 1)]
    [string]$Find = "",

    [string]$Adb = "",
    [string]$Serial = "127.0.0.1:7555",
    [switch]$All
)

$ErrorActionPreference = "Stop"

if ($PSVersionTable.PSEdition -eq "Core") {
    Write-Error "This script needs Windows PowerShell 5.1 for WinRT. Run: powershell.exe -ExecutionPolicy Bypass -File `"$PSCommandPath`" ..."
    exit 2
}

# ---------------------------------------------------------------- screenshot
if ($Pull) {
    if (-not $Adb) {
        $cands = @($env:ADB,
                   (Get-Command adb -ErrorAction SilentlyContinue).Source,
                   "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe",
                   "C:\Program Files\Netease\MuMuPlayer-12.0\shell\adb.exe",
                   "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe") | Where-Object { $_ }
        foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { $Adb = $c; break } }
    }
    if (-not $Adb -or -not (Test-Path -LiteralPath $Adb)) { Write-Error "adb not found; pass -Adb"; exit 2 }
    & $Adb connect $Serial 2>&1 | Out-Null
    $tmpRemote = "/sdcard/ocr_shot.png"
    $tmpLocal = Join-Path $env:TEMP ("ocr_shot_" + [DateTime]::Now.ToString("HHmmss") + ".png")
    & $Adb -s $Serial shell "screencap -p $tmpRemote" 2>&1 | Out-Null
    & $Adb -s $Serial pull $tmpRemote $tmpLocal 2>&1 | Out-Null
    & $Adb -s $Serial shell "rm -f $tmpRemote" 2>&1 | Out-Null
    if (-not (Test-Path -LiteralPath $tmpLocal)) { Write-Error "screencap failed"; exit 2 }
    $Image = $tmpLocal
    Write-Verbose "screenshot: $Image"
}

if (-not (Test-Path -LiteralPath $Image)) { Write-Error "image not found: $Image"; exit 2 }
$Image = (Resolve-Path -LiteralPath $Image).Path

# ---------------------------------------------------------------------- OCR
Add-Type -AssemblyName System.Runtime.WindowsRuntime

$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq "AsTask" -and
    $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq "IAsyncOperation``1"
})[0]

function Await($WinRtTask, $ResultType) {
    $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
    $netTask.Result
}

[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.StorageFile, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null

$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (-not $engine) {
    Write-Error "no OCR engine - install a language pack: Settings > Time & Language > Language > add 中文(简体) with Optical character recognition"
    exit 2
}

$file    = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Image)) ([Windows.Storage.StorageFile])
$stream  = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap  = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$result  = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
$stream.Dispose()

# --------------------------------------------------------------- collect lines
$lines = @()
foreach ($line in @($result.Lines)) {
    $ws = @($line.Words)
    if ($ws.Count -eq 0) { continue }
    $cx = 0.0; $cy = 0.0; $left = [double]::MaxValue; $top = [double]::MaxValue
    $right = 0.0; $bottom = 0.0
    foreach ($w in $ws) {
        $r = $w.BoundingRect
        $cx += $r.X + $r.Width / 2
        $cy += $r.Y + $r.Height / 2
        if ($r.X -lt $left) { $left = $r.X }
        if ($r.Y -lt $top) { $top = $r.Y }
        if (($r.X + $r.Width) -gt $right) { $right = $r.X + $r.Width }
        if (($r.Y + $r.Height) -gt $bottom) { $bottom = $r.Y + $r.Height }
    }
    $n = [double]$ws.Count
    $lines += [pscustomobject]@{
        Text   = $line.Text
        Flat   = ($line.Text -replace "\s+", "")
        X      = [int][math]::Round($cx / $n)
        Y      = [int][math]::Round($cy / $n)
        Left   = [int]$left
        Top    = [int]$top
        Right  = [int]$right
        Bottom = [int]$bottom
    }
}

Write-Host ("image : $Image") -ForegroundColor DarkGray
Write-Host ("engine: " + $engine.RecognizerLanguage.LanguageTag + "   lines: " + $lines.Count) -ForegroundColor DarkGray

if ($All -or [string]::IsNullOrWhiteSpace($Find)) {
    Write-Host ""
    "{0,6} {1,6}  {2}" -f "X", "Y", "TEXT"
    foreach ($l in $lines) { "{0,6} {1,6}  {2}" -f $l.X, $l.Y, ($l.Text -replace "\s+", "") }
    if (-not $All -and [string]::IsNullOrWhiteSpace($Find)) {
        Write-Host "`n(pass -Find <text> to get a tap target)" -ForegroundColor DarkGray
    }
    exit 0
}

# -------------------------------------------------------------------- matching
$needle = $Find -replace "\s+", ""
$hits = @($lines | Where-Object { $_.Flat.ToLower().Contains($needle.ToLower()) })

if ($hits.Count -eq 0) {
    Write-Host "`nno match for '$Find'" -ForegroundColor Yellow
    Write-Host "closest lines:" -ForegroundColor DarkGray
    $lines | Sort-Object { [math]::Abs($_.Text.Length - $needle.Length) } | Select-Object -First 5 |
        ForEach-Object { "  {0,6} {1,6}  {2}" -f $_.X, $_.Y, $_.Flat }
    exit 1
}

Write-Host ""
if ($hits.Count -gt 1) { Write-Host ("{0} matches - refine -Find if the wrong one is picked" -f $hits.Count) -ForegroundColor Yellow }

foreach ($h in $hits) {
    Write-Host ("{0,6} {1,6}   {2}" -f $h.X, $h.Y, $h.Flat) -ForegroundColor Green
    Write-Host ("       bounds [{0},{1}][{2},{3}]   adb shell input tap {4} {5}" -f `
        $h.Left, $h.Top, $h.Right, $h.Bottom, $h.X, $h.Y) -ForegroundColor DarkGray
}

exit 0
