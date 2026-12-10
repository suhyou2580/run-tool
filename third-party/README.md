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

## 2. The built APK is arm64 — it will not install on an x86_64 emulator

```kotlin
// locationspoofer-4.0.2/app/build.gradle.kts  (top level, applies to debug AND release)
splits { abi { isEnable = true; reset(); include("arm64-v8a", "armeabi-v7a"); isUniversalApk = false } }

// locationspoofer-1.35/app/build.gradle.kts
splits { abi { isEnable = true; reset(); include("arm64-v8a"); isUniversalApk = false } }
```

**Neither includes `x86_64`.** This is deliberate — the AMap and Baidu SDKs are
native and the release builds target phones.

That collides with this repository's own setup guide, which pins a **MuMu x86_64**
instance (`docs/REQUIREMENTS.md`: Android 15 / SDK 35 / x86_64). Two different
things are being described and they were not reconciled:

- `docs/REQUIREMENTS.md` and `docs/DEPLOYMENT.md` describe the **hook module**
  (FitRelief), which is pure dex and genuinely runs on x86_64.
- These two apps are **native and arm64**, so they need an **arm64** device or an
  arm64 emulator instance.

Read it as: the FitRelief half of this repository is architecture-agnostic; the
LocationSpoofer half is not.

### If you specifically need it on x86_64

```kotlin
// app/build.gradle.kts
splits { abi { include("arm64-v8a", "x86_64") } }   // or drop `splits` entirely
```

Whether that succeeds depends on the AARs: if `libs.amap.map` ships no `x86_64`
slice, Gradle produces an APK whose native libs are incomplete and the map will
crash rather than render. Check before spending time:

```powershell
# after a build, list what actually landed in the APK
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
