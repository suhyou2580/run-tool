# Third-party apps

Two source trees of the same family, plus everything that bites when you build
one of them on a new machine.

| Directory | Version | Application id | ABI in the built APK | Status |
| --- | --- | --- | --- | --- |
| **`locationspoofer-1.35/`** | **1.35.1** (code 50) | `com.suseoaa.locationspoofer.fork` | `arm64-v8a` **only** | **the build installed on the reference device** |
| `locationspoofer-4.0.2/` | 4.0.2 (code 40002) | `com.lili679280.locationspoofer` | `arm64-v8a`, `armeabi-v7a` | public fork, modular reference implementation |

Both are GPL-3.0. Nothing else in this repository is.

---

## 1. The map is black unless you supply your own AMap key

**This is the #1 reason a fresh clone shows a black map.** It is not a bug and not
a missing library.

Both trees call, at runtime, in `LocationApp`:

```kotlin
MapsInitializer.updatePrivacyShow(this, true, true)
MapsInitializer.updatePrivacyAgree(this, true)
MapsInitializer.setApiKey(customApiKey)          // ← empty here = black map
AMapLocationClient.setApiKey(customApiKey)
ServiceSettings.getInstance().setApiKey(customApiKey)
```

`customApiKey` comes from the app's own settings screen. If it is blank, or if it
is a key that does not match this build, the AMap SDK refuses to initialise and
the `TextureMapView` renders black with no error dialog.

### Why a key that works for 1.35 will not work for 4.0.2

AMap keys are bound to **two** things when you create them:

1. the **application id** (package name)
2. the **SHA1 of the signing certificate**

| | 1.35.1 | 4.0.2 |
| --- | --- | --- |
| package | `com.suseoaa.locationspoofer.fork` | `com.lili679280.locationspoofer` |

Different package → **the key is invalid regardless of how correct it is**. You
must create a separate key per app id.

### And why a debug build will be black even with a correct key

`assembleDebug` signs with the debug keystore, whose SHA1 differs from your release
keystore's. If your AMap key was registered against the **release** SHA1, the debug
APK fails the same check.

So there are three independent ways to get a black map:

| Cause | Fix |
| --- | --- |
| no key entered in the app settings | enter one |
| key registered for the other tree's package | create a key for this package |
| debug build + key registered against release SHA1 | either register the debug SHA1 as a second key, or build release |

### Getting the SHA1 for a keystore

```powershell
keytool -list -v -keystore keystore\LocationSpoofer.keystore -alias locationspoofer |
  Select-String "SHA1:"
```

Register at <https://console.amap.com/dev/key/app> — choose **Android platform**,
paste the package name and that SHA1.

The other providers need the same treatment, independently:

| Provider | Where | Key field in the app settings |
| --- | --- | --- |
| AMap / 高德 | <https://console.amap.com/dev/key/app> | `amapApiKey` |
| Baidu / 百度 | <https://lbsyun.baidu.com/apiconsole/key> | `baiduApiKey` |
| Google | <https://console.cloud.google.com/google/maps-apis/credentials> | `googleApiKey` |

Only the key for the engine you pick matters; the selector falls back to whichever
provider actually has a key (`AppUiState.kt`: `amapApiKey.isNotBlank() -> MapEngine.AMAP`).

### Build-time key injection is a different thing

Both `build.gradle.kts` also read `AMAP_API_KEY` from the environment or
`local.properties` and write it into `manifestPlaceholders`. That value lands in the
manifest for the *location* service, not the map renderer, and it is optional —
leaving it out does not by itself cause a black map. The runtime key from the
settings screen is what the map needs.

---

## 2. The APK is arm64, and an x86_64 emulator cannot load its native libraries

```kotlin
// locationspoofer-4.0.2/app/build.gradle.kts  (top level, applies to debug AND release)
splits { abi { isEnable = true; reset(); include("arm64-v8a", "armeabi-v7a"); isUniversalApk = false } }

// locationspoofer-1.35/app/build.gradle.kts
splits { abi { isEnable = true; reset(); include("arm64-v8a"); isUniversalApk = false } }
```

**Neither includes `x86_64`**, and this is not a setting you can flip: the AMap and
Baidu SDKs arrive as AARs (`com.amap.api:3dmap:10.0.600`,
`com.baidu.lbsyun:BaiduMapSDK_Map:8.2.0`) that contain **only arm64 slices**. Both
trees build a native, architecture-bound APK — the 4.0.2 tree included, despite
having no `.so` files in its source.

> **Correction to an earlier version of this page:** it claimed 4.0.2 was pure dex
> and would run on x86_64. That was wrong. Counting `.so` in the source tree misses
> the AARs.

### Why an x86_64 MuMu cannot simply translate it

The device advertises arm64 support, and the advertisement is misleading:

```
ro.dalvik.vm.native.bridge = libnb.so             ← a NativeBridge is configured
ro.dalvik.vm.isa.arm64     = x86_64               ← arm64 declared as translated
ro.product.cpu.abilist     = x86_64,arm64-v8a,x86 ← a claim, not a capability
/system/lib64/arm64        = 372 files            ← the directory exists
```

Measured, both installation modes fail:

| Mode | Failure |
| --- | --- |
| `extractNativeLibs=false` | `dlopen ".../base.apk!/lib/arm64-v8a/libBaiduMapSDK_base_v8_2_0.so" is for EM_AARCH64 (183) instead of EM_X86_64 (62)` |
| extracted (`lib/` on disk) | library loads, but JNI registration fails: `No implementation found for ... JNITools.initClass(...)` |

MuMu's own log explains why:

```
TranslateGameManager: supportTranslateReally=false
```

`libnb` is a **game-oriented** translation layer, applied to a whitelist of games.
Arbitrary third-party apps are never translated. `abilist` listing `arm64-v8a` is a
declaration this app does not benefit from.

**So on an x86_64 MuMu instance neither tree can render a map.** The engine never
initialises — the AMap key is never consulted, and a black map here is *not* a key
problem.

### Which environment actually works

| Environment | Map renders? |
| --- | --- |
| arm64 phone | **yes** |
| arm64 emulator instance | **yes** |
| x86_64 MuMu / LDPlayer / BlueStacks | **no** — native map SDKs cannot load |
| x86_64 with `x86_64` added to `splits` | **no** — the AARs contain no such slice |

On an x86_64-only host the only real route is to drop the map dependency and drive
the spoofer by coordinates instead of picking points off a map — a code change, not
a configuration change.

### Reconciling with the rest of this repo

`docs/REQUIREMENTS.md` pins an **x86_64 MuMu** instance. That guide describes the
**hook module** (FitRelief), which is genuinely pure dex and runs there fine. The
LocationSpoofer half is native and needs arm64. The two halves have different
architecture requirements and should be set up on different environments.

What is left in `lib/` after a build tells you the truth faster than the config:

```powershell
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::OpenRead("app\build\outputs\apk\release\app-arm64-v8a-release.apk").Entries |
  Where-Object { $_.FullName -like "lib/*" } | Select-Object FullName
```

The 1.35.1 APK on the device is a useful reference — its native payload is:

```
lib/arm64-v8a/libAMapSDK_MAP_v10_0_600.so      19.5 MB
lib/arm64-v8a/libBaiduMapSDK_map_v8_1_0.so     16.6 MB
lib/arm64-v8a/libBaiduMapSDK_base_v8_1_0.so     0.6 MB
lib/arm64-v8a/liblocSDK8b.so                    0.4 MB
lib/arm64-v8a/libtiny_magic.so                  0.1 MB
```

No `x86_64` directory at all.

---

## 3. Building either tree

Gradle's own wrapper jar **is included** (47 KB each, Apache-2.0) — a fresh clone
can build without running `gradle wrapper` first.

```powershell
cd third-party\locationspoofer-1.35
$env:ANDROID_HOME = "C:\path\to\Android\Sdk"   # or write sdk.dir into local.properties
.\gradlew.bat assembleRelease
```

Requirements: **JDK 17+**, Android SDK **platform 35**, build-tools 34+.

Each tree pins its own Gradle distribution:

| Tree | Gradle |
| --- | --- |
| 1.35 | 8.13 (Tencent mirror — swap the `distributionUrl` in `gradle-wrapper.properties` if that mirror is unreachable) |
| 4.0.2 | 9.6.1 (services.gradle.org) |

Signing: both `build.gradle.kts` read `keystore.properties` from the repo root. That
file is **not** in this repository — create your own:

```properties
storeFile=keystore/your.keystore
keyAlias=youralias
keyPassword=<yours>
storePassword=<yours>
```

Release builds fail without it. Do not try to reuse a keystore you do not own —
signing with the same certificate is what lets an APK be accepted as an update to
an existing install.

---

## 4. Quick symptom table

| Symptom | Cause | Where |
| --- | --- | --- |
| black map, no error | no AMap key in settings | §1 |
| black map, key entered | key registered for a different package | §1 |
| black map, release key present | debug build, debug SHA1 not registered | §1 |
| `INSTALL_FAILED_NO_MATCHING_ABIS` | trying an arm64 APK on an x86_64 emulator | §2 |
| `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | installed a build signed with a different key | §3 |
| both apps installed, settings separate | different application ids — expected | README table above |
| release build fails at signing | no `keystore.properties` | §3 |
