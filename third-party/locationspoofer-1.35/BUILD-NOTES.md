# Build and deploy notes — LocationSpoofer 1.35.1

This is the build that runs on the reference device. Everything below was measured
against it.

| | |
| --- | --- |
| Application id | `com.suseoaa.locationspoofer.fork` |
| Version | 1.35.1 (versionCode 50) |
| Structure | single module (`app/`), 63 Kotlin files, 20 180 lines |
| Hook layer | one 278 KB `LocationHooker.kt` |
| Built APK ABI | **`arm64-v8a` only** |
| Gradle | 8.13 (Tencent mirror in `gradle-wrapper.properties`) |
| minSdk / target / compile | 26 / 35 / 35 |

Read [SOURCE.md](SOURCE.md) for provenance and what was excluded from the snapshot.

---

## 1. Windows build resources

The snapshot ships no binaries except Gradle's own wrapper jar, which **is**
included (48 KB, Apache-2.0) — a fresh clone can build without regenerating it.

| Resource | Version | Why | Where |
| --- | --- | --- | --- |
| **JDK** | **17 or newer** | AGP 8.x requires 17 | <https://adoptium.net/> or `winget install EclipseAdoptium.Temurin.21.JDK` |
| **Android SDK platform** | **35** | `compileSdk = 35` | SDK Manager |
| **Android build-tools** | 34.0.0+ | `aapt2`, `d8`, `zipalign`, `apksigner` | SDK Manager |
| **Gradle** | 8.13 | pinned in the wrapper properties | fetched automatically by `gradlew` |
| **adb** | any | install the APK | ships with the emulator |
| **Android Studio** | optional | convenience only | — |

**Not needed:** NDK, CMake, Python, Visual Studio.

### Build

```powershell
cd third-party\locationspoofer-1.35
$env:ANDROID_HOME = "C:\path\to\Android\Sdk"    # or write sdk.dir into local.properties
.\gradlew.bat assembleRelease
```

> **Use `assembleRelease`, not `assembleDebug`.** AMap keys bind to the signing
> certificate SHA1. The debug keystore's SHA1 differs from your release keystore's,
> so a key registered against release will make a debug build show a **black map**.
> See §3.

### Passing version properties from PowerShell

`-PappVersionName=1.35.1` unquoted gets split at the dot and Gradle reports
`Task '.35.1' not found`. Use the environment variables the build also reads:

```powershell
$env:APP_VERSION_NAME = '1.35.1'
$env:APP_VERSION_CODE = '50'
.\gradlew.bat assembleRelease
```

Other Windows build traps — curl revocation check (`--ssl-no-revoke`), SDK package
ids with a minor version (`platforms;android-37.2`), GitHub transfer resets — are
in [../../docs/BUILDING.md](../../docs/BUILDING.md#build-chain-traps-on-windows).

If the Tencent mirror is unreachable, change `distributionUrl` in
`gradle\wrapper\gradle-wrapper.properties` to the official
`https://services.gradle.org/distributions/gradle-8.13-bin.zip`.

### Signing

`build.gradle.kts` reads `keystore.properties` from the repository root. That file is
**not** in this repository — create your own:

```properties
storeFile=keystore/your.keystore
keyAlias=youralias
keyPassword=<yours>
storePassword=<yours>
```

Without it the release build fails at the signing step. Do not reuse a keystore you
do not own: signing with the same certificate is what lets an APK be accepted as an
update to an existing install.

---

## 2. Device side: root is granted per app

Upstream README, verbatim: **"基于 KernelSU / APatch / Magisk 获取底层 Root 权限，并利用
LSPosed (libxposed API 101+) 框架在 Zygote 阶段注入目标应用进程"**.

Three capabilities, not one:

| Capability | Needed for | Where |
| --- | --- | --- |
| **Root** (KernelSU / APatch / Magisk) | hooks in `system_server` — location service, Wi-Fi, telephony, Bluetooth | root manager |
| **Xposed framework** (LSPosed / Vector, API 101+) | injecting into the **target** app's process | framework manager |
| **Mock-location app** (developer options) | the no-root fallback only | Settings |

### The grant step people skip

```
1. Open your root manager (KernelSU / APatch / Magisk)
2. Find com.suseoaa.locationspoofer.fork
3. Grant superuser, permanently
4. Launch the app once
```

**Without that grant the app starts, the UI works, and nothing is spoofed.** There is
no error dialog. This is the single most time-wasting failure mode.

### No-root fallback

Upstream README §免 Root 模式: when the Xposed module is inactive the app falls back
to the system mock-location interface. Much weaker — it only affects
`LocationManager` results, not the system services, and `OP_MOCK_LOCATION` is then
genuinely set, which [../../docs/ENV-HIDING.md](../../docs/ENV-HIDING.md) exists to
hide.

---

## 3. Maps: three providers, and the key binds to package + SHA1

The hook layer covers three providers — counted from `xposed/LocationHooker.kt`:
**AMap/高德 81 references**, Baidu 62, Tencent 46. AMap is the UI default.

These are not SDK integrations in the module: there is no map SDK compiled into the
*hook* code. The app's own UI does embed them (see §4), and the hook rewrites what a
map SDK *inside the target app* computes.

### Key registration is per app, and per certificate

Both the application id and the signing SHA1 are part of the key:

| Item | This build |
| --- | --- |
| package | `com.suseoaa.locationspoofer.fork` |
| debug certificate SHA1 | `28:57:07:CB:D5:4E:49:69:D6:66:20:61:69:CB:14:21:7C:5B:5A:85` |

Register at <https://console.amap.com/dev/key/app> → Android platform → paste the
package name and the SHA1 of **the keystore you actually sign with**. A key
registered against any other SHA1 answers `INVALID_USER_SCODE`, and the map stays
black.

Extract your own SHA1:

```powershell
keytool -list -v -keystore keystore\LocationSpoofer.keystore -alias locationspoofer |
  Select-String "SHA1:"
```

| Provider | Console | Field in the app settings |
| --- | --- | --- |
| AMap / 高德 | <https://console.amap.com/dev/key/app> | `amapApiKey` |
| Baidu / 百度 | <https://lbsyun.baidu.com/apiconsole/key> | `baiduApiKey` |
| Google | <https://console.cloud.google.com/google/maps-apis/credentials> | `googleApiKey` |

The engine selector falls back to whichever provider has a non-blank key.

---

## 4. Architecture: it runs on x86_64 — the map is a WebView

**Verified by launching it and looking at the screen**: on the x86_64 MuMu instance
the AMap panel renders normally — streets, place names, the 「高德地图」 logo,
coordinates, working buttons.

The map is drawn by **WebView**, not by the AMap native SDK:

```
# the app process has Chromium's webview, not the map SDK
grep -oE '/[^ ]*\.so' /proc/<pid>/maps | grep -i webview
  libwebviewchromium_loader.so
  libwebviewchromium_plat_support.so

# no process anywhere has an amap/baidu library mapped
for p in /proc/[0-9]*; do grep -qsE 'amap|baidu' $p/maps && echo $pid; done
  (no output)
```

So the 19.5 MB `libAMapSDK_MAP_v10_0_600.so` in the APK is **never loaded** — tiles
come from the WebView path. That is why an `arm64-v8a`-only APK works on x86_64: the
code that would require arm64 never runs.

### What does fail: a rebuilt APK

The installed build reports:

```
extractNativeLibs = false      → libraries mapped straight out of the APK
primaryCpuAbi     = arm64-v8a
lib/arm64/        → empty      (nothing extracted, as expected)
```

A rebuild can land differently — AGP version, `useLegacyPackaging`, signing or
install path — and then the map SDK *is* loaded and *does* fail:

| Rebuild symptom | Meaning |
| --- | --- |
| `dlopen "...libBaiduMapSDK_base_v8_2_0.so" is for EM_AARCH64 (183) instead of EM_X86_64 (62)` | the native library was reached this time and the host could not satisfy the ABI |
| `No implementation found for ... JNITools.initClass(...)` | extracted first, then JNI registration failed |

Those are properties of that particular build, not of the app. **The installed build
works.** If a rebuild produces them, packaging changed and the native path is now
being taken — check `extractNativeLibs` in `dumpsys package` before chasing keys or
code.

> **Correction.** Earlier revisions of these notes claimed the map was black on
> x86_64 and built a whole capability matrix around it ("map needs native, injection
> does not"). The measured fact — no `amap` library is mapped — is real; the
> conclusion drawn from it was wrong, because rendering goes through WebView. The
> mistake was never looking at the screen.
## 5. Deploying

```powershell
adb install -r app\build\outputs\apk\release\app-arm64-v8a-release.apk

# confirm what landed
adb shell dumpsys package com.suseoaa.locationspoofer.fork | Select-String versionName
```

Then:

1. grant root (§2)
2. enable the module in LSPosed/Vector, scope = the **target** app
3. reboot
4. configure the route from the app's own UI — by coordinates if the map panel is
   black on your host (§4)

Verify it is actually injecting:

```powershell
adb shell "logcat -d | grep -E 'LocationSpoofer.*\[PUSH\] Native|POLLER' | tail -5"
```

`native=1` in a `POLLER` line means the system-level hook is working. That is the
signal that matters; `amap=0` is not a failure on x86_64.

---

## 6. Symptom table

| Symptom | Cause | Section |
| --- | --- | --- |
| black map, no error | no AMap key in settings | §3 |
| black map, key entered | key registered for a different package or SHA1 | §3 |
| black map, key correct | debug build (debug SHA1 not registered) | §1, §3 |
| `INVALID_USER_SCODE` | key's SHA1 does not match the signing certificate | §3 |
| black map after a **rebuild** | packaging changed, native map lib now loaded and failing | §4 |
| UI works but nothing is spoofed | root not granted to this app | §2 |
| `INSTALL_FAILED_NO_MATCHING_ABIS` | installing a build whose `primaryCpuAbi` the host cannot satisfy | §4 |
| release build fails at signing | no `keystore.properties` | §1 |
