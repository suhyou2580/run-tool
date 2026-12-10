# Building

No Gradle, no Android Studio. Four Android SDK tools plus a JDK, driven by one PowerShell script.

## What gets downloaded

`tools/build.ps1` fetches the toolchain into `apkbuild/` (git-ignored) on first run:

| Artifact | URL | Used for |
| --- | --- | --- |
| OpenJDK 21 (zip) | `https://aka.ms/download-jdk/microsoft-jdk-21-windows-x64.zip` | `javac`, `keytool` |
| Android build-tools r34 | `https://dl.google.com/android/repository/build-tools_r34-windows.zip` | `aapt2`, `d8`, `zipalign`, `apksigner` |
| Android platform 35 | `https://dl.google.com/android/repository/platform-35_r02.zip` | `android.jar` for `javac` |

Extraction uses `System.IO.Compression.ZipFile` — `Expand-Archive` is roughly 100× slower on these sizes.

## Manual build, step by step

```powershell
$base = "apkbuild"
$jdk  = "$base\jdk\jdk-21.0.13.1+2"
$ajar = "$base\plat\android-35\android.jar"
$bt   = "$base\bt\android-14"
$env:JAVA_HOME = $jdk
$env:PATH = "$jdk\bin;$env:PATH"
```

### 1. Compile the stubs

The module links against the real Xposed API at runtime, so the API only needs to exist at compile time. Hand-written stubs under `module/stubs` provide exactly the members the module references; their signatures must match upstream or you get `NoSuchMethodError` at runtime.

```powershell
$stubs = (Get-ChildItem -Recurse "module\stubs" -Filter *.java | ForEach-Object FullName)
& "$jdk\bin\javac.exe" -encoding UTF-8 -nowarn -source 11 -target 11 `
    -classpath $ajar -d "$base\build\api" $stubs
```

### 2. Compile the module

```powershell
& "$jdk\bin\javac.exe" -encoding UTF-8 -nowarn -source 11 -target 11 `
    -classpath "$ajar;$base\build\api" -d "$base\build\mod" `
    "module\src\com\mumu\fitrelief\Hook.java"
```

### 3. Dex

```powershell
$cls = (Get-ChildItem -Recurse "$base\build\mod" -Filter *.class | ForEach-Object FullName)
& "$bt\d8.bat" --release --min-api 29 --lib $ajar --output "$base\build\dex" $cls
```

### 4. Resource-less APK skeleton

```powershell
& "$bt\aapt2.exe" link -o "$base\build\base.apk" -I $ajar `
    --manifest "module\AndroidManifest.xml" --min-sdk-version 29 --target-sdk-version 34
```

### 5. Pack dex + entry point

`tools/add_dex.py` appends `classes.dex` and `assets/xposed_init` to that skeleton. Without `assets/xposed_init` the framework will not know which class to load.

```powershell
python tools\add_dex.py --base $base
```

### 6. Align and sign

```powershell
& "$bt\zipalign.exe" -f -p 4 "$base\build\unsigned.apk" "$base\build\aligned.apk"

# first time only
& "$jdk\bin\keytool.exe" -genkeypair -keystore "$base\build\fitrelief.jks" -alias fitrelief `
    -keyalg RSA -keysize 2048 -validity 10000 -storepass fitrelief123 -keypass fitrelief123 `
    -dname "CN=FitRelief,OU=Local,O=Local,L=Local,ST=Local,C=CN" -noprompt

& "$bt\apksigner.bat" sign --ks "$base\build\fitrelief.jks" --ks-key-alias fitrelief `
    --ks-pass pass:fitrelief123 --key-pass pass:fitrelief123 `
    --out "$base\build\FitRelief.apk" "$base\build\aligned.apk"
```

`apksigner verify --verbose` reports v3-only, which is fine on Android 15.

## Install and enable

```powershell
adb install -r "$base\build\FitRelief.apk"
adb reboot                      # mandatory, see below
```

Then in Vector / LSPosed Manager: **Modules → FitRelief → toggle on → scope → tick Alipay → Apply**, then reboot again if the module was not enabled before.

Coordinates for driving the manager over adb vary by resolution; dump the hierarchy instead of guessing:

```powershell
adb shell uiautomator dump /sdcard/u.xml
adb pull /sdcard/u.xml
```

## Errors that will bite you

| Symptom | Cause | Fix |
| --- | --- | --- |
| `javac: 非法字符: '\ufeff'` / `invalid character: '\ufeff'` | source written as UTF-8 **with BOM** | write with `New-Object System.Text.UTF8Encoding($false)`; if already written, read, `TrimStart([char]0xFEFF)`, write back |
| `ExceptionInInitializerError` with `Handler.<init>` → NPE on `Looper.mQueue` | a `static final Handler` was initialised in the class body. The module class is loaded inside a freshly forked zygote process where the main looper does not exist yet | lazily create the handler on first use; never touch `Looper`/`Handler` in static initialisers |
| `cannot find symbol: getHandle()` | `Sensor#getHandle` is `@hide` | reflect: `Sensor.class.getDeclaredMethod("getHandle")`, fall back to the `mHandle` field |
| `class not found: android.content.ContextImpl` in the log | LSPosed's legacy bridge does not expose `XposedBridge.BOOTCLASSLOADER`, so hidden framework classes are unreachable from the module loader | hook `android.content.ContextWrapper` instead — it is public and every call site goes through it |
| Module installed but zero log lines | `/data/app/~~xxx==` path changed on reinstall, lspd's cached `apk_path` is stale | `adb reboot`; `force-stop` of the target is not enough. If it still fails, `sh /data/adb/lspd/cli modules disable <pkg>` then `enable` to make the daemon re-resolve the path |
| `zipalign: Unable to open unsigned.apk` / `apksigner: FileNotFoundException` | step 3 or 5 failed silently | check `Get-ChildItem $base\build\dex` for `classes.dex` before continuing |
| `control server failed: EADDRINUSE` | several Alipay processes race for 127.0.0.1:28600 | harmless — the config-file channel still works; to silence it, only start the server when `processName == packageName` |

## Verifying a build

```powershell
adb shell "logcat -d -s FitRelief | grep -E 'loading into|sensor hooks installed|pedometer hooked|FORCE-TRUE|authState'"
```

A healthy install shows, per process: `loading into …`, `hooked int api android.content.ContextWrapper force=true n=5`, `pedometer hooked … n=22`, and at runtime `authState":"authed"`.
