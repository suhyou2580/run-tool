# LocationSpoofer 1.35.1 — the build actually installed

This is the **exact source of the APK running on the reference device**. Not a
fork, not a mirror — the local build tree it was compiled from.

| | |
| --- | --- |
| Application id | **`com.suseoaa.locationspoofer.fork`** |
| Version name | **1.35.1** (versionCode 50) |
| Source | local build tree, verified against `dumpsys package` on the device |
| Device install time | 2026-12-06 23:29:22 |
| Language | Kotlin — **63 files, 20 180 lines** |
| Structure | **single module** (`app/`) |
| minSdk / targetSdk / compileSdk | 26 / 35 / 35 |
| Licence | see `LICENSE` |

Verified match: `build.gradle.kts` declares
`androidApplicationId by extra("com.suseoaa.locationspoofer.fork")`, and
`adb shell dumpsys package com.suseoaa.locationspoofer.fork` reports
`versionName=1.35.1 versionCode=50`. Same package, same version.

## What is inside

```
app/src/main/
├── java/com/suseoaa/locationspoofer/
│   ├── xposed/LocationHooker.kt     278 KB — every hook in one file
│   ├── service/                     foreground spoofing service
│   ├── data/                        Room entities, repositories, settings
│   ├── ui/                          Compose screens
│   ├── provider/                    ContentProvider entry points
│   ├── di/                          dependency injection
│   ├── utils/                       coordinate conversion, helpers
│   └── viewmodel/
└── res/, resources/
```

The 278 KB single-file hooker is the thing worth reading. Everything in
[TECHNICAL_OVERVIEW.md](../../docs/TECHNICAL_OVERVIEW.md) and
[MODIFICATION_MAP.md](../../docs/MODIFICATION_MAP.md) applies conceptually, but the
code shape is different from this repository's own module: one file, no module
boundaries, class names inlined at each hook site.

## What was deliberately excluded

| Excluded | Why |
| --- | --- |
| `keystore/`, `keystore.properties` | **signing private key** — uploading it would let anyone sign APKs accepted as updates to this app |
| `local.properties` | machine-specific `sdk.dir=D:\AndroidDev\sdk` |
| `build/`, `.gradle/`, `.kotlin/` | build output — a 52 MB release APK and intermediates |
| `gradle-wrapper.jar` | binary; regenerate with `gradle wrapper` |

The API-key fields in the source (`amapApiKey`, `baiduApiKey`, `googleApiKey`,
`wigleApiToken`, `opencellidApiToken`) are all declared with **empty defaults** and
set at runtime through settings — no real credential is committed.

## Building it

Same requirements as any modern Android build (JDK 17+, SDK 35, Gradle 8.x) — see
[BUILD-NOTES.md](BUILD-NOTES.md) §1.

Before building, create `keystore.properties` and a keystore, or the release build
fails at the signing step:

```properties
storeFile=keystore/LocationSpoofer.keystore
keyAlias=locationspoofer
keyPassword=<yours>
storePassword=<yours>
```

Do not reuse the original key even if you have it — signing with the same
certificate is what lets an APK be accepted as an update to an existing install.
For a rebuild of this source, a fresh key plus `adb uninstall` is the clean route.

## On the maps

This build **bundles the map SDKs as native libraries**. They are `arm64-v8a` only,
which is why the map panel cannot render on an x86_64 emulator while the spoofing
itself still works — see [BUILD-NOTES.md](BUILD-NOTES.md) §4. From the installed APK:

```
lib/arm64-v8a/libAMapSDK_MAP_v10_0_600.so      19.5 MB   ← 高德, the default
lib/arm64-v8a/libBaiduMapSDK_map_v8_1_0.so     16.6 MB
lib/arm64-v8a/libBaiduMapSDK_base_v8_1_0.so     0.6 MB
lib/arm64-v8a/liblocSDK8b.so                    0.4 MB
lib/arm64-v8a/libtiny_magic.so                  0.1 MB   ← Alibaba security SDK
```

That is why the installed APK is 50.8 MB while the source tree is 1.19 MB, and why
**this build is arm64-v8a only** — the release output on the build machine is named
`LocationSpoofer_v1.35.1_50-arm64-v8a-release.apk`. The AMap and Baidu SDKs ship no
x86_64 slices, so this particular APK cannot run on an x86_64 emulator regardless of
what the module code could do.

If you need it on an x86_64 emulator, **there is no route.** Both trees carry
arm64-only map SDKs, and MuMu's NativeBridge does not translate third-party apps
(`TranslateGameManager: supportTranslateReally=false`). Measured evidence:
[../README.md](../README.md) §2.
