# run-tool

Tooling and findings from reverse-engineering the **"健身运动 / Physical activity" permission gate** that Alipay's campus-running mini programs present inside an Android emulator.

The gate does not come from Android. It comes from Alipay's own pedometer SDK, and it is decided in three independent layers. This repo ships the module that answers all three, plus the method that got there.

> Everything here was derived by experiment against a live install (Alipay `com.eg.android.AlipayGphone` on Android 15 / SDK 35, MuMu emulator, KernelSU + Zygisk Next + Vector). No decompiled payload is redistributed; see [LICENSE](LICENSE).

> **[Disclaimer](DISCLAIMER.md)** — provided solely for software development study,
> technical research, Android internals analysis and compatibility testing in
> authorised environments. This is **not** an authorisation to fabricate exercise
> records, circumvent assessments, or deceive any platform. Read it before using
> anything here.

> **Looking for the location spoofer installed on the device?** It is
> [`third-party/locationspoofer-1.35/`](third-party/locationspoofer-1.35/SOURCE.md) —
> version 1.35.1, package `com.suseoaa.locationspoofer.fork`. Build notes (root
> grant, map keys, x86_64 caveats):
> [BUILD-NOTES.md](third-party/locationspoofer-1.35/BUILD-NOTES.md).

---

## Before anything else — download the emulator

This repository is **not** a self-contained app. It is a hook module that runs
inside an Android emulator; on its own it does nothing at all. Three things must
exist before any command below means anything:

| # | What to install | Download | Why it cannot be skipped |
|---|---|---|---|
| 1 | **An Android emulator — [MuMu Player 12](https://mumu.163.com/)** | <https://mumu.163.com/> | there is no Android device in this project; every command targets this emulator |
| 2 | **Root — [KernelSU](https://github.com/tiann/KernelSU/releases)** 3.2.5 (or Magisk) | <https://github.com/tiann/KernelSU/releases> | the module installs into `/data/adb`; root is the only way in |
| 3 | **Hook framework — [Zygisk Next](https://github.com/Dr-TSNG/ZygiskNext/releases) + [Vector](https://github.com/JingMatrix/Vector/releases)** 2.2 | links beside | the module *is* an Xposed module; without the framework it is inert |

**Step zero is downloading and installing the emulator.** Nothing in this
repository — no script, no module, no check — does anything until MuMu (or an
equivalent emulator) is installed, rooted and running.

LDPlayer 9 and BlueStacks 5 are documented as working too, but MuMu Player 12 is
what was built and verified against (Android 15 / SDK 35 / x86_64).

> **One exception to this setup.** The optional location spoofer in
> [`third-party/locationspoofer-1.35/`](third-party/locationspoofer-1.35/SOURCE.md)
> ships an **`arm64-v8a`-only APK**. On the x86_64 emulator described above its
> **map panel renders black** — the AMap/Baidu native libraries cannot load — but its
> **location injection still works**, because that is a Java hook inside
> `system_server`. Enter coordinates as text instead of clicking the map. Details:
> [third-party/README.md](third-party/README.md).

| | |
| --- | --- |
| Full list, versions, and a verify command per item | [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) |
| Order of installation, a check after every step | [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) |
| "Is my machine ready?" — 25 automated checks | `powershell -File tools\preflight.ps1` |

---

## The problem

A mini program (Alipay's rendering container, `XRiverActivity`) shows, on tapping **Start**:

> 申请健身运动权限 — 请到"手机设置-权限管理"中给支付宝授予"健身运动"权限后使用，否则无法记录你的运动

The message is wrong. Everything it asks for is already granted:

| What it claims is missing | Actual state |
| --- | --- |
| Android `ACTIVITY_RECOGNITION` | `granted=true`, `flags=[USER_SET]` |
| Settings → App → Alipay → Permissions | 「身体活动」listed under **Allowed** |
| AppOps `ACTIVITY_RECOGNITION` | `allow` for all 75 packages |
| Alipay's own permission cache `PermissionGateResult.xml` | `GrantStatus_..._ACTIVITY_RECOGNITION = 1` (= granted, calibrated against CAMERA/READ_SMS which read `2`) |

So `pm grant` cannot fix it. Neither can revoking, re-granting, restarting the process, or clearing the app.

## The three layers that actually gate it

### Layer 1 — Alipay's pedometer SDK, not Android permissions

Class names harvested from the 21 dex files of the Alipay APK:

```
com.alipay.mobile.healthcommon.jsapi.PedometerKitBridgeExtension
  ├─ getAuthTypesArray(...)        -> ["sensor"]
  ├─ isSensorAvailable(apiContext) -> false      ← the actual gate
  └─ packageStateInfoParam(...)    -> {"authState":"unauthed", ...}

com.alipay.mobile.healthcommon.jsapi.PedometerBridgeExtension        (26 methods)
com.alipay.mobile.healthcommon.H5Plugin.PedometerRemoteApi
com.alipay.mobile.healthcommon.PedometerServiceImpl / PedometerServiceNoOp
com.alipay.mobile.healthcommon.PermissionPedometerCompat
com.alipay.mobile.healthcommon.permission.pedometer.PedometerPermissionGuide
com.alibaba.health.pedometer.core.PedometerSDK
com.alibaba.health.pedometer.core.datasource.sensor.core.SensorPedometer
com.alibaba.health.pedometer.core.datasource.feature.PedometerStatus$StatusCode
```

`isSensorAvailable` answers `false` because the emulator's sensor HAL ships no step counter. Force it to `true` and the SDK reports the sport authorization as granted:

```
FORCE-TRUE PedometerKitBridgeExtension#isSensorAvailable
packageStateInfoParam(...) -> {"authOpen":true,"authState":"authed","authType":"sensor",
                              "extInfo":{"status":"authed","source":"sensor"}}
```

The dialog disappears. **This is the single most important hook in the project.**

### Layer 2 — sensor list / cadence waveform

The emulator exposes 17 sensors (accelerometer, gyro, magnetometer, orientation, ambient temperature, proximity, light, pressure + fused) and **no `STEP_COUNTER(19)` / `STEP_DETECTOR(18)`**.

Two separate things are needed:

1. **Existence** — make `getDefaultSensor(int)` / `getSensorList(int)` / `getFullSensorList()` report a virtual step counter, so capability probes pass.
2. **Data** — hook the *host's own* `SensorEventListener` implementations and rewrite `SensorEvent.values` in place, so anything that integrates acceleration keeps producing a running waveform.

Approach 2 is taken from [DragonRun](https://github.com/iceandwatersoul0104/DragonRun)'s `SensorHooks`:

```java
phase = 2 * PI * (cadence / 60.0) * t;
values[1] = cos(phase) * 1.5;
values[2] = 9.81 + sin(phase) * 3.5;
```

Listeners actually caught in the Alipay process:

```
com.alipay.mobileaix.feature.sensor.SensorFeatureTask            (device fingerprinting)
com.alibaba.ariver.commonability.map.app.core.SensorEventHelper  (mini program accelerometer)
com.loc.ey / com.amap.api.mapcore.util.aa                        (AMap)
```

### Layer 3 — permission probes (defensive)

Even though layer 1 turned out to be the real gate, the module still answers every fitness-related probe, because older builds and other apps do check:

| Target | Behaviour |
| --- | --- |
| `android.content.ContextWrapper` (5 int + 7 void methods) | `check*` / `checkSelfPermission` return `GRANTED`; `enforce*` never throw |
| `android.app.AppOpsManager` (43 methods) | `unsafeCheckOp*` / `checkOp*` / `noteOp*` / `startOp*` → `MODE_ALLOWED` |
| `android.app.ApplicationPackageManager` | `checkPermission` → granted |
| `androidx.core.content.PermissionChecker` / `ContextCompat` | → granted |
| `android.provider.Settings$Secure#getString` | `mock_location` masked to `"0"` |

`android.content.ContextImpl` is **not** reachable from a LSPosed module: the legacy bridge does not expose `XposedBridge.BOOTCLASSLOADER`, so `Class.forName` fails inside the module's class loader. `ContextWrapper` covers the same call sites.

## Repo layout

```
module/                     FitRelief — the LSPosed module
  AndroidManifest.xml
  assets/xposed_init        entry point declaration
  src/com/mumu/fitrelief/Hook.java
  stubs/                    hand-written Xposed API stubs (compile-time only)
tools/
  preflight.ps1             self-check: host, adb, device, root, framework, module, live state
  build.ps1                 fetch toolchain + compile + dex + sign  (no Gradle)
  add_dex.py                pack classes.dex and assets/xposed_init into the APK
  ocr-find.ps1              locate on-screen text with Windows OCR and print tap coordinates
scripts/
  90-mumu-fitness-grant.sh  KernelSU boot script: appops allow + pm grant for all users
  audit-fitness.sh          one-shot audit of the fitness permission state
docs/
  **MODIFICATION_MAP.md**  why every hook is where it is — start here
  TECHNICAL_OVERVIEW.md     how the three layers fit together, end to end
  PORTING_GUIDE.md          taking this to a different app
  REQUIREMENTS.md           what to install, where to get it, how to verify it
  DEPLOYMENT.md             zero-to-working walkthrough, step by step with checks
  BUILDING.md               toolchain, exact commands, troubleshooting
  FINDINGS.md               everything learned, with evidence
  ENV-HIDING.md             hiding an independent app from a target's package scan
  MULTIUSER.md              making modules work inside a cloned profile
  upstream/vector-1067.md   field report + workaround for Vector's multi-user scope drop
  zh/                       original Chinese operations manual (primary source)
  evidence/                 captures below (screenshots + logs, no personal data)

third-party/
  locationspoofer-1.35/     GPL-3.0 source of the location spoofer — 1.35.1, com.suseoaa.locationspoofer.fork
```

## Quick start

Full walkthrough: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

```powershell
# 0. what is missing on this machine?  (host tools, adb, device, root, Zygisk,
#    Vector, users, module, scope, live injection, permission, watchdog)
powershell -ExecutionPolicy Bypass -File tools\preflight.ps1

# 1. fetch toolchain (JDK 21, android-35 platform jar, build-tools r34) + build + sign
powershell -ExecutionPolicy Bypass -File tools\build.ps1

# 2. install
adb install -r build\FitRelief.apk

# 3. enable in Vector/LSPosed, scope = Alipay, then reboot
adb reboot

# 4. push the boot script that keeps the permission granted
adb push scripts\90-mumu-fitness-grant.sh /data/adb/service.d/
adb shell chmod 755 /data/adb/service.d/90-mumu-fitness-grant.sh

# 5. drive cadence from outside the app (the module reads this every second)
adb shell 'echo "cadence=178 enabled=1" > /data/data/com.eg.android.AlipayGphone/files/fitrelief.cfg'
```

Verify:

```powershell
adb shell "logcat -d -s FitRelief | grep -E 'loading into|FORCE-TRUE|authState|cfg <-'"
```

Look for `authState":"authed"` — that means layer 1 was answered.

## Requirements

**Full shopping list, with download links and a verification command per item:
[docs/REQUIREMENTS.md](docs/REQUIREMENTS.md).**

At a glance:

| Layer | What you install yourself | Verified version |
| --- | --- | --- |
| Emulator | **MuMu Player 12** (LDPlayer / BlueStacks also work) | Android 15, SDK 35, x86_64 |
| Root | **KernelSU** (or Magisk) | 3.2.5 |
| Zygisk | **Zygisk Next** | latest |
| Hook framework | **Vector** (or LSPosed) | 2.2 / API 102 |
| Host tools | Git, Python 3, PowerShell, adb | Python 3.12 |
| Optional | LocationSpoofer, for route simulation | 1.35.1 |

Nothing binary is committed. `tools/build.ps1` pulls the toolchain itself:

- OpenJDK 21 — `https://aka.ms/download-jdk/microsoft-jdk-21-windows-x64.zip`
- build-tools r34 — `https://dl.google.com/android/repository/build-tools_r34-windows.zip`
- platform 35 — `https://dl.google.com/android/repository/platform-35_r02.zip`

## Known limits

- **The post-gate identity check is not a hook target — but it has a password fallback.** Once the permission gate clears, the mini program shows a 「人脸核身提醒」; following it lands not on a camera but on Alipay's `PayPwdDialogActivity`, i.e. a 6-digit payment password that the account owner simply types. **Verified 2026-12-10 on the reference setup: the business flow completes without any face capture.** See [docs/FINDINGS.md](docs/FINDINGS.md) §7.
- **Alipay's risk control is native.** `libsgmain` reads `/proc/self/maps`, `/proc/self/mounts` and scans for `su` binaries. Java-level hooks and `resetprop` do not reach that layer. Device-fingerprint spoofing alone did not get a fresh login through.
- **Do not change the device fingerprint on a device that is already logged in.** Alipay binds its session to the device identity; flipping `ro.product.device` invalidates the session and escalates risk control.
- **Cloned profiles need the module installed inside them too** — see [docs/MULTIUSER.md](docs/MULTIUSER.md).

## Reading order

Three documents carry the reasoning, and they are deliberately separate from the
code:

| Document | Answers |
| --- | --- |
| **[MODIFICATION_MAP.md](docs/MODIFICATION_MAP.md)** | **Why is each hook placed where it is?** For every intervention: what Android does natively, what fails, which alternative hook points were rejected and why, what the change costs, and whether the technique transfers to another app. This is the one to read first and the one to keep current — code says what, this says why. |
| [TECHNICAL_OVERVIEW.md](docs/TECHNICAL_OVERVIEW.md) | How the three layers (permission probes → sensor capability → SDK decision) fit together, the process/lifecycle model, and the config channel. |
| [PORTING_GUIDE.md](docs/PORTING_GUIDE.md) | How to analyse a different app and migrate: how to tell which layer is blocking, static and dynamic discovery, what transfers verbatim and what must be rewritten, and the traps. |

Setup and operations live in [REQUIREMENTS.md](docs/REQUIREMENTS.md),
[DEPLOYMENT.md](docs/DEPLOYMENT.md) and [BUILDING.md](docs/BUILDING.md).

## Third-party source

`third-party/locationspoofer-1.35/` — the location spoofer this setup runs.

| | |
| --- | --- |
| Version | **1.35.1** (versionCode 50) |
| Application id | `com.suseoaa.locationspoofer.fork` |
| Verified against | `adb shell dumpsys package …` reports `versionName=1.35.1 versionCode=50` |
| Structure | single module, 63 Kotlin files, 20 180 lines, one 278 KB `LocationHooker.kt` |
| Licence | **GPL-3.0** |

The publisher's repository is gone and the upstream project withdrew its source, so
this snapshot is the only surviving copy of the tree that actually runs here.

> **Before you build it, read [third-party/README.md](third-party/README.md).**
> Three things bite every fresh clone: the map is **black without your own AMap
> key** (keys bind to package name *and* signing SHA1); **root is granted per app**
> and withholding it fails silently; and on **x86_64 the map is black but the
> spoofing still works** — map rendering needs nativearm64 libraries, location
> injection does not.

Provenance and what was excluded: [SOURCE.md](third-party/locationspoofer-1.35/SOURCE.md).
Build, root, keys, architecture, deployment: [BUILD-NOTES.md](third-party/locationspoofer-1.35/BUILD-NOTES.md).

**The GPL-3.0 licence applies only to that directory.** Everything else here is MIT
— do not copy code across that boundary unless you mean the result to be GPL-3.0 too.

Both are independent apps, not modules of this project, and notably their
`AntiDetectionHooker` hides the *use* of mock location only — **not** their own
package name. For the package-scan layer see [docs/ENV-HIDING.md](docs/ENV-HIDING.md).

## Chinese originals

`docs/zh/OPERATIONS.md` is the original Chinese operations manual this repository
grew out of: command-level, and the source of much of `DEPLOYMENT.md`. It stays
in the language it was written in because it is a primary source rather than a
translation.

`tools/docx_read.py` is the small docx→text helper used to read the reference
document (`word/document.xml` → paragraphs, no third-party dependency).

## Evidence

`docs/evidence/` holds only captures that carry no personal data:

| File | Shows |
| --- | --- |
| `系统权限-身体活动已允许.png` | Android already had the permission granted |
| `03-模块运行日志.txt` | hook installation, the `FORCE-TRUE` line and the resulting `authState` |
| `hook运行日志.txt` | framework load lines per process |

Screenshots of the mini program itself are **deliberately not included**: they
carry the campus name, account chrome and a live feed of other users' display
names. The permission-cache dump is omitted for the same reason — it embeds an
Alipay account UID. Everything asserted in `FINDINGS.md` is reproducible from the
commands quoted there; none of those commands depend on the removed images.

## Credits

- [iceandwatersoul0104/DragonRun](https://github.com/iceandwatersoul0104/DragonRun) (GPL-3.0) — the `SensorHooks` cadence-waveform technique this project adapts.
- [uy-li/runhook](https://github.com/uy-li/runhook) — original step-frequency takeover (credited upstream).
- [Acooldog/fuckschoolrun](https://github.com/Acooldog/fuckschoolrun) (GPL-3.0) — route simulation / location injection reference.
- [dixueshizi/crossspace](https://github.com/dixueshizi/crossspace) — confirmed that clone spaces are multi-user profiles and `am switch-user` cannot succeed.

## License

MIT. See [LICENSE](LICENSE). Third-party material under
`third-party/locationspoofer-1.35/` is GPL-3.0.

## Disclaimer

**[DISCLAIMER.md](DISCLAIMER.md)** — provided solely for software development
study, technical research, analysis of Android system internals, and
compatibility testing in authorised environments. It is not an authorisation for
any real-world activity, assessment, or business process. Users are responsible
for compliance with their local laws, the relevant platform's terms of service,
and their institution's rules, and for the consequences of their own use.
