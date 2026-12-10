# Build and deploy notes

What this source snapshot needs on Windows, what it needs on the device, and —
most importantly — **why building it does not give you the APK that is installed**.

Read [SOURCE.md](SOURCE.md) first for provenance and licence.

---

## 0. Version mismatch: this is a different app

This is the single most important thing on this page.

| | Repository snapshot | Installed on the reference device |
| --- | --- | --- |
| `APP_VERSION_NAME` | **4.0.2** | **1.35.1** |
| `APP_VERSION_CODE` | 40002 | — |
| Application id | **`com.lili679280.locationspoofer`** | **`com.suseoaa.locationspoofer.fork`** |
| Origin | `liliwiki/LocationSpoofer`, "modified from LocationSpoofer 3.0.0" | `suseoaa` fork, publisher account gone |

Consequences, in order of how much they surprise people:

1. **Building this source installs a second, different app.** Different application
   id means Android treats them as unrelated. It will not upgrade, replace, or
   overwrite the 1.35.1 build — both can be installed side by side, with separate
   settings and separate scope entries.
2. **The UI will not match.** 4.0.2 is a multi-module rewrite (`app`, `app-ui`,
   `core-data`, `core-geo`, `service`, `xposed`); the 1.35.1 APK is a much earlier
   layout. Screenshots and instructions for one do not describe the other.
3. **The hook surface may differ.** The `xposed/` module here targets libxposed
   API 101+; a 1.35.x build may use a different API generation.
4. **1.35.1's source exists locally, at `../locationspoofer-1.35/`.** Its publisher
   is unresolvable on GitHub, but the original build tree was preserved on the build
   machine and is included in this repository — verified against the device
   (`com.suseoaa.locationspoofer.fork`, versionName 1.35.1, versionCode 50). **If you
   want the app that is actually installed, build that tree, not this one.**

So: if the goal is "get back to what was installed", building this is the wrong
tool. If the goal is "have a buildable location spoofer to study", this is the
right one.

---

## 1. Windows build resources

This snapshot ships **no binaries** — `gradle-wrapper.jar` and any `.jar`/`.apk`
were excluded on purpose. Everything below must be present on the machine.

| Resource | Version | Why | Where |
| --- | --- | --- | --- |
| **JDK** | **17 or newer** | AGP 8.x requires 17; the project targets a modern Kotlin/JVM toolchain | <https://adoptium.net/> or `winget install EclipseAdoptium.Temurin.21.JDK` |
| **Android SDK platform** | 34 or 35 | `compileSdk` | SDK Manager |
| **Android build-tools** | 34.0.0+ | `aapt2`, `d8`, `zipalign`, `apksigner` | SDK Manager |
| **Gradle** | 8.x | the wrapper jar is missing from this snapshot | <https://gradle.org/releases/> or `winget install Gradle.Gradle` |
| **Android Studio** (optional) | any recent | convenience; not required — `gradlew` works from a terminal | <https://developer.android.com/studio> |
| **adb** | any | install the built APK | ships with the emulator |

**Not needed:** NDK, CMake, Python, Visual Studio. The project contains **zero
native sources** (see §4).

### Getting the wrapper back

The wrapper jar is included in this repository, so this is only needed if it is
missing.

```powershell
cd third-party\locationspoofer-4.0.2
gradle wrapper --gradle-version 8.7    # regenerates gradle\wrapper\gradle-wrapper.jar
```

Then build **release**, not debug:

```powershell
$env:ANDROID_HOME = "C:\Users\<you>\AppData\Local\Android\Sdk"
# or write sdk.dir= into local.properties
.\gradlew.bat assembleRelease
```

> **Use `assembleRelease`.** A debug build is signed with the debug keystore, and
> AMap keys are bound to the signing SHA1 — so a key registered against your release
> certificate will make the debug build show a **black map**. See
> [../README.md](../README.md) §1.

Release builds need a `keystore.properties` at the repo root; without it the signing
step fails. See [../README.md](../README.md) §3.

Output: `app\build\outputs\apk\release\` — application id
`com.lili679280.locationspoofer`, version 4.0.2, ABI `arm64-v8a` + `armeabi-v7a`.

### If you only want to read the code

You do not need any of the above. The sources are plain Kotlin and are readable in
any editor; `xposed/src/main/java/com/vincenthzr/locationspoofer/xposed/` is where
the technique lives.

---

## 2. Device-side: root is required

The upstream README is explicit, and this is easy to miss when the app appears to
"just work":

> 项目基于 **KernelSU / APatch / Magisk** 获取底层 Root 权限，并利用
> **LSPosed (libxposed API 101+)** 框架在 Zygote 阶段注入目标应用进程

Three different capabilities are involved, and they are not the same thing:

| Capability | Needed for | How |
| --- | --- | --- |
| **Root** (KernelSU / APatch / Magisk) | system-level hooks that must run in `system_server` — location service, Wi-Fi service, telephony, Bluetooth | root manager, grant the app superuser |
| **Xposed framework** (LSPosed / Vector, **libxposed API 101+**) | injecting into *target* app processes (the mini program's host) | framework manager, set scope |
| **Mock-location app** (developer options) | the no-root fallback path only | Settings → Developer options |

### The actual grant step

Root access is **per app**, not global. After installing:

```
1. Open your root manager (KernelSU / APatch / Magisk)
2. Find `com.lili679280.locationspoofer` (or `com.suseoaa.locationspoofer.fork`
   for the build already on the device)
3. Grant superuser, permanently
4. Open the app once so it can request what it needs
```

Without that grant the app starts, the UI works, and the spoofing silently does
nothing — the system-side hooks never install. There is no error dialog; this is
the failure mode that wastes the most time.

### No-root fallback

`README.md` §免 Root 模式: when the Xposed module is not active, the app falls back
to the system's mock-location interface (developer options → mock location app).
That path is much weaker: it only affects `LocationManager` results, not the
system services, and `OP_MOCK_LOCATION` is then genuinely set — which
[../docs/ENV-HIDING.md](../../docs/ENV-HIDING.md) exists to hide.

---

## 3. Maps: three providers, not one

The UI defaults to one provider, but the hook layer supports three. Counted in
`xposed/src/main/java/com/vincenthzr/locationspoofer/xposed/hooks/`:

| Provider | Hooker file | Occurrences | Notes |
| --- | --- | --- | --- |
| **AMap / 高德** | `AMapHooker.kt` | **81** | the default in the UI; also what the Alipay mini program uses |
| Baidu / 百度 | `BaiduMapHooker.kt` | 62 | |
| Tencent / 腾讯 | `TencentMapHooker.kt` | 46 | |

These are **not** SDK integrations. No map SDK is compiled in, no API keys are
needed, and the app does not call the providers' services. The hookers rewrite what
a map SDK *inside the target app* computes — GCJ-02 / BD-09 coordinate conversion
around the target's own calls. That is why the module works on a target app whose
map provider it was never told about: it intercepts the SDK the target already
embedded.

Practical consequence: "which map does the target use" matters for picking which
hooker does the work, and that is determined by inspecting the **target**, not by
configuring this app. See [../../docs/PORTING_GUIDE.md](../../docs/PORTING_GUIDE.md) §1.

Coordinates: China's map providers use GCJ-02 (AMap, Tencent) and BD-09 (Baidu),
which are offset from WGS-84. Converting wrong produces a consistent ~500 m error —
far enough to be outside a campus running loop. `utils/CoordinateConverter.kt`
handles this; verify the datum before blaming the hook.

---

## 4. Architecture: no native code, so no ABI constraint

| | |
| --- | --- |
| Native libraries (`.so`) shipped | **0** |
| `abiFilters` in `app/build.gradle.kts` | `arm64-v8a`, `armeabi-v7a` |
| `externalNativeBuild` / NDK usage | none |

Because there is not a single native library, the APK is pure dex. It runs wherever
ART runs:

- **`x86_64` emulator (MuMu / LDPlayer / BlueStacks)** — works. The `abiFilters`
  entries are declarations, not requirements; with no `.so` to match, there is
  nothing for them to filter out.
- **`arm64-v8a` real device** — works, and this is the primary target.
- **32-bit `armeabi-v7a`** — works in principle; untested here.

So x86 in this repository's own documentation (`docs/REQUIREMENTS.md` pins
Android 15 / x86_64 MuMu) is a statement about **where this was verified**, not a
restriction of the app. A reader on an arm64 phone can build and run the same APK.

One caveat that does not come from the app: **the target app** may itself have
native libraries, and *its* ABI set is what matters for whether the target runs on
your device. The module's own ABI set is irrelevant.

---

## 5. Deploying a build

```powershell
# install the freshly built 4.0.2 (a NEW app, not an upgrade)
adb install -r app\build\outputs\apk\debug\app-debug.apk

# confirm what you actually got
adb shell dumpsys package com.lili679280.locationspoofer | Select-String versionName
```

Then, on the device:

1. grant root (see §2)
2. enable the module in LSPosed/Vector, set scope to the **target** app
3. reboot
4. configure the route inside LocationSpoofer's own UI

Nothing here touches the installed `com.suseoaa.locationspoofer.fork` 1.35.1 — that
app keeps its own data and its own scope rows.
