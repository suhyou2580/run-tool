# LocationSpoofer — third-party source snapshot

This directory is a **verbatim source snapshot** of a third-party project, kept
here because the original repository no longer publishes code.

## Why it is here

The app installed on the reference device is `com.suseoaa.locationspoofer.fork`
(v1.35.1). Its publisher account (`suseoaa`) is no longer resolvable on GitHub —
the fork this project was built from is gone.

The upstream project still exists but **has removed its source**: at the time of
writing `HuangZhuoRui/LocationSpoofer` contains only `LICENSE` + two README files
(about 14 KB total). The project has been rebranded as *AwesomeDroid* and now
describes itself as an "Android 17 development/testing simulator".

The snapshot below is the closest surviving complete source tree: a fork
(`liliwiki/LocationSpoofer`) whose namespace is the **original author's**,
`com.vincenthzr.locationspoofer`, described upstream as "modified from
LocationSpoofer 3.0.0".

| | |
| --- | --- |
| Source | `https://github.com/liliwiki/LocationSpoofer` (`main`) |
| Parent | originally `HuangZhuoRui/LocationSpoofer` (source withdrawn) |
| **Version** | **4.0.2** (versionCode 40002) |
| Namespace | `com.vincenthzr.locationspoofer` |
| Application id | `com.lili679280.locationspoofer` |
| Language | Kotlin (243 files, 0 Java) |
| Native libraries | **none in the source tree** — but `libs.amap.map` (`com.amap.api:3dmap:10.0.600`) and `libs.baidu.map` are AARs that carry arm64 `.so` files, so the **built APK is arm64-bound** (see BUILD-NOTES §4) |
| Maps hooked | AMap/高德 (81 refs), Baidu (62), Tencent (46) |
| Root required | **yes** — KernelSU / APatch / Magisk (see BUILD-NOTES §2) |
| Licence | **GPL-3.0** — see `LICENSE` in this directory |
| Snapshot size | ~2.5 MB, 308 files |

This is **not** byte-identical to the APK on the device: the installed build came
from a different fork and carries a different application id. Treat it as the
reference implementation of the technique, not as a build of the APK.

> **Read [BUILD-NOTES.md](BUILD-NOTES.md) before building.** The short version:
> this source builds **4.0.2** under `com.lili679280.locationspoofer`, while the
> device runs **1.35.1** as `com.suseoaa.locationspoofer.fork`. Different project
> line, different package — the build installs **alongside**, it does not upgrade.
> The source of the installed 1.35.1 build is in **`../locationspoofer-1.35/`**.

## Licence note

This subdirectory is GPL-3.0. The rest of this repository is MIT. They are kept
separate on purpose: GPL-3.0 obligations apply to everything under
`third-party/locationspoofer-4.0.2/`, and to nothing outside it. Do not copy code from
here into the MIT-licensed parts of this repo unless you intend the result to be
GPL-3.0 as well.

`gradle-wrapper.jar` and other binaries were excluded when snapshotting
(`.gitignore`); run `gradle wrapper` inside the directory if you want to build it.

## What is worth reading

The `xposed/` module is the interesting part — a full system-level spoofing
implementation:

```
xposed/src/main/java/com/vincenthzr/locationspoofer/xposed/
├── LocationHooker.kt              entry point, wires everything together (57 KB)
├── hooks/
│   ├── AntiDetectionHooker.kt     hides the *use* of mock location (11 KB)  ← read this
│   ├── SystemLocationServiceHooker.kt   system_server location service (90 KB)
│   ├── LocationProviderHooker.kt  LocationManager providers
│   ├── LocationGetterHooker.kt    Location getters (lat/lon/accuracy/time)
│   ├── GnssStatusHooker.kt        GNSS satellite status
│   ├── NmeaSpoofing.kt            NMEA sentences
│   ├── SensorStepHooker.kt        step counter / detector (25 KB)
│   ├── SystemWifiServiceHooker.kt Wi-Fi scan + connection (42 KB)
│   ├── SystemTelephonyServiceHooker.kt  cell towers
│   ├── SystemBluetoothServiceHooker.kt  BLE scan results
│   ├── SystemAppOpsHooker.kt      AppOps answers
│   └── network/                   builders for fake scan/state payloads
└── utils/                         framework config, hot reload, coordinate conversion
```

`AntiDetectionHooker.kt` is the closest analogue to this repository's own work.
It hooks exactly three surfaces:

1. `AppOpsManager.checkOp/noteOp/...` — `OP_MOCK_LOCATION` (58) answers
   `MODE_IGNORED`, location ops answer `MODE_ALLOWED`
2. `Settings.Secure.getString` — `mock_location` reads `"0"`
3. `Context/ContextWrapper.checkPermission` — location permissions answer
   `PERMISSION_GRANTED`

It deliberately avoids `ClassLoader.loadClass` / `Class.forName` /
`Throwable.getStackTrace` hooks, noting that they cause class-loader deadlocks
and ANRs on ART (Android 14–16). That design note is worth taking seriously.

## What it does *not* do

**It never hides its own package name.** A target app can still see
`com.suseoaa.locationspoofer.fork` in `PackageManager.getInstalledPackages()`, and
package-name blocklists are a common risk-control input.

For that layer — hiding an independent app from a target's package scan — see
[`../../docs/ENV-HIDING.md`](../../docs/ENV-HIDING.md), which documents the
`PackageManager` hook surface and gives a reference implementation.
