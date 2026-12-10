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

## 2. Two independent capabilities: the map needs native code, location injection does not

**This distinction is the whole answer to "why does mine work".**

| Capability | Implementation | Needs native `.so`? | On x86_64 MuMu |
| --- | --- | --- | --- |
| **Location injection** | Xposed hook on `system_server`'s `GnssLocationProvider` (Java) | **no** | **works** |
| Map rendering | AMap / Baidu `TextureMapView` | **yes** | **black** |

The app can be fully functional while its map is black. Measured on the running
1.35.1 process on an x86_64 MuMu instance:

```
# the map libraries are not mapped into the process at all
cat /proc/<pid>/maps | grep -iE 'amap|baidu'        ->  (empty)

# but injection is running continuously
logcat | grep -c 'LocationSpoofer.*\[PUSH\] Native' ->  98
logcat | grep 'POLLER'                              ->  native=1 amap=0 baidu=0 tencent=0
```

`native=1` means the **system-level** hook is live; `amap=0 baidu=0 tencent=0` means
no map SDK hook ever fired. The `[PUSH]` lines name the target explicitly:

```
[PUSH] Native(GCJ-02 lat=26.56967... lng=101.72489...):
       com.android.server.location.gnss.GnssLocationProvider$$ExternalSyntheticLambda22
```

That is a hook inside `system_server`, not inside a map view. Which is why an
x86_64 host can run the spoofer at full effect with a black map panel — you pick
coordinates by text/lat-lng instead of clicking the map.

**So a black map on x86_64 is a UI limitation, not a functional one.** Do not
confuse the two, and do not conclude the app is unusable from the map alone.

### Why the map is black: native slices, and a NativeBridge that refuses

```kotlin
// locationspoofer-4.0.2/app/build.gradle.kts  (top level, applies to debug AND release)
splits { abi { isEnable = true; reset(); include("arm64-v8a", "armeabi-v7a"); isUniversalApk = false } }

// locationspoofer-1.35/app/build.gradle.kts
splits { abi { isEnable = true; reset(); include("arm64-v8a"); isUniversalApk = false } }
```

**Neither includes `x86_64`**, and this is not a setting you can flip: the AMap and
Baidu SDKs arrive as AARs (`com.amap.api:3dmap:10.0.600`,
`com.baidu.lbsyun:BaiduMapSDK_Map:8.2.0`) containing **only arm64 slices**. Both
trees build a native, architecture-bound APK — the 4.0.2 tree included, despite
having no `.so` files in its source.

> **Corrections to earlier versions of this page.** It first claimed 4.0.2 was pure
> dex and would run on x86_64 (wrong — counting `.so` in the source misses the
> AARs). It then claimed neither tree could run on x86_64 at all (also wrong — only
> the map needs native code; injection runs fine).

The device advertises arm64 support, and the advertisement is misleading:

```
ro.dalvik.vm.native.bridge = libnb.so             ← a NativeBridge is configured
ro.dalvik.vm.isa.arm64     = x86_64               ← arm64 declared as translated
ro.product.cpu.abilist     = x86_64,arm64-v8a,x86 ← a claim, not a capability
/system/lib64/arm64        = 372 files            ← the directory exists
```

And MuMu's own log says why third-party apps do not benefit:

```
TranslateGameManager: onAppLaunch: packageName = com.suseoaa.locationspoofer.fork,
                      hasPackageLaunchedBefore = false,
                      supportTranslateReally = false, isLocalTranslateEnabled = false
```

`libnb` translates a whitelist of **games**. So the arm64 map libraries are never
mapped in, and `TextureMapView` has nothing to render into.

Measured, both installation modes fail for the map libraries specifically:

| Mode | Failure |
| --- | --- |
| `extractNativeLibs=false` | `dlopen ".../libBaiduMapSDK_base_v8_2_0.so" is for EM_AARCH64 (183) instead of EM_X86_64 (62)` |
| extracted (`lib/` on disk) | library loads, but JNI registration fails: `No implementation found for ... JNITools.initClass(...)` |

### What this means per environment

| Environment | Map | Location injection |
| --- | --- | --- |
| arm64 phone | **yes** | yes |
| arm64 emulator instance | **yes** | yes |
| **x86_64 MuMu / LDPlayer / BlueStacks** | **black** | **yes — this is the setup actually in use** |
| x86_64 with `x86_64` added to `splits` | still black | yes |

If you need a working map on x86_64 the only route is to drop the map dependency and
drive the spoofer by coordinates — a code change, not a configuration change. If you
only need the spoofing to work, x86_64 is fine and the map panel is cosmetic.

### Reconciling with the rest of this repo

`docs/REQUIREMENTS.md` pins an **x86_64 MuMu** instance. That guide describes the
**hook module** (FitRelief), which is pure dex and runs there fine. The
LocationSpoofer half is native *only in its map UI*, so the same x86_64 host runs
both — with LocationSpoofer's map panel black.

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
