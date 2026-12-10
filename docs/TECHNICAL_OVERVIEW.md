# Technical Overview

How this project actually works, from zygote fork to a running step counter.

This is the map. For the *reasoning* behind each intervention — why that
particular hook point and not another — read [MODIFICATION_MAP.md](MODIFICATION_MAP.md),
which is the authoritative document. For what to re-research when the target app
changes, see [PORTING_GUIDE.md](PORTING_GUIDE.md).

---

## 1. One sentence

An LSPosed module that runs inside the Alipay process and answers three
independent questions the app asks about its environment: *"may I use your
sensors?"*, *"do you have a step counter?"*, and *"is this device the kind of
device I trust?"* — the third question is not answered by this project and is
documented as a known gap.

---

## 2. The three layers

The permission dialog is produced by an application-level decision that is
downstream of three separate layers. Each layer can be answered independently, and
each has a different blast radius.

```
┌─────────────────────────────────────────────────────────────────┐
│  Layer 3 — Alipay pedometer SDK                                 │
│  PedometerKitBridgeExtension#isSensorAvailable() -> false       │
│  → packageStateInfoParam() -> {"authState":"unauthed"}          │
│  → ariver shows 「申请健身运动权限」                              │
│  ── this is the actual gate ──                                   │
├─────────────────────────────────────────────────────────────────┤
│  Layer 2 — Android sensor capability                            │
│  SensorManager.getDefaultSensor(TYPE_STEP_COUNTER) -> null      │
│  The emulator's sensor HAL has 17 sensors, none of them a step  │
│  counter or step detector.                                      │
├─────────────────────────────────────────────────────────────────┤
│  Layer 1 — permission probes                                    │
│  checkPermission / AppOps / PermissionChecker / Settings.Secure │
│  Defensive: answering these was not what cleared the dialog, but │
│  older builds and other apps do read them.                       │
└─────────────────────────────────────────────────────────────────┘
```

**Solving layer 3 alone clears the dialog.** Layers 1 and 2 exist because the
same code path is reached from several directions depending on Alipay version,
mini program, and whether a location SDK is also in play.

---

## 3. Layer 1 — permission probes

### The original mechanism

Android gates dangerous permissions in `ContextWrapper.checkPermission()`,
which delegates to `ActivityManager.checkPermission()` in system_server. Apps
cannot fake this; the answer comes from a different process.

`AppOpsManager` is a second, independent gate used for finer-grained controls —
`OP_MOCK_LOCATION` (58) is what "developer options → mock location app" writes.

### What the module does

It hooks the **public** `android.content.ContextWrapper`, not
`android.content.ContextImpl`. This is not stylistic: `ContextImpl` is a hidden
framework class and LSPosed's legacy bridge does not expose
`XposedBridge.BOOTCLASSLOADER`, so `Class.forName("android.content.ContextImpl")`
throws inside the module's own class loader. `ContextWrapper` is public, and
every call site in an app goes through it.

| Surface | Methods | Answer |
|---|---|---|
| `ContextWrapper` | 5 `int` returning, 7 `void` | `GRANTED` / no throw |
| `ApplicationPackageManager` | `checkPermission` | `GRANTED` |
| `AppOpsManager` | 43 methods (`checkOp*`, `noteOp*`, `startOp*`, `unsafeCheckOp*`, …) | `MODE_ALLOWED` |
| `PermissionChecker` / `ContextCompat` | `checkSelfPermission` | `GRANTED` |
| `Settings.Secure` | `getString` | `mock_location` → `"0"` |

---

## 4. Layer 2 — the sensor capability

### The original mechanism

`SensorManager` is a thin client over `system_server`'s `SensorService`, which
talks to the HAL. `getSensorList(TYPE_STEP_COUNTER)` returns what the HAL
reports; `registerListener()` routes events from the HAL back into the app's
`SensorEventListener`.

### The limitation

The emulator's HAL (`/vendor/etc/sensors/hals.conf` → a real-device dump,
`android.hardware.sensors@2.1-impl.kona.so`) advertises 17 sensors and **no**
`STEP_COUNTER(19)` or `STEP_DETECTOR(18)`. Verified with `dumpsys sensorservice`.

There are two distinct problems here, and they need different fixes:

1. **Existence** — a capability probe fails because the sensor is absent.
2. **Data** — even if you invent a sensor handle, no events ever arrive for it,
   because the HAL has nothing to emit.

### What the module does

**Existence**: hook `getDefaultSensor(int)`, `getSensorList(int)`,
`getFullSensorList()` on `SystemSensorManager` and inject a constructed `Sensor`
object for types 18 and 19. The object is built by reflection — `Sensor`'s
no-arg constructor is hidden, and every field (`mType`, `mName`, `mVendor`,
`mHandle`, `mMaxRange`, `mResolution`, `mPower`, `mMinDelay`, `mMaxDelay`,
`mFlags`, `mStringType`, `mRequiredPermission`) is written directly.

**Data**: do **not** try to fake the HAL. Instead, hook the host's own
`SensorEventListener` implementations: intercept `registerListener()`, take the
`Class` of the listener argument, hook *that class's* `onSensorChanged`, and
rewrite `SensorEvent.values` in place:

```java
phase = 2 * Math.PI * (cadence / 60.0) * t;
values[1] = cos(phase) * 1.5;          // horizontal
values[2] = 9.81 + sin(phase) * 3.5;   // vertical, gravity included
```

This works because any step-counting logic that *derives* steps from acceleration
(Alipay's `SensorFeatureTask`, AMap, the mini program's `SensorEventHelper`) sees
a coherent waveform, while anything that asks the HAL directly sees nothing —
which is exactly the same situation as a real phone that lacks a hardware
pedometer.

Registration for the invented handles is intercepted too (`registerListenerImpl`),
because those handles do not exist in the HAL and a real registration would never
call back. A 500 ms ticker emits +2 steps instead.

---

## 5. Layer 3 — the actual gate

### The original mechanism

Alipay's health SDK exposes a JS bridge to mini programs. The mini program calls
`getAuthTypesArray()` / `isSensorAvailable()` / `packageStateInfoParam()`, and the
JS side decides whether to show the permission prompt.

`PackageStateInfo` has two independent concepts:

- `authCanOpen` — can the user be sent to Settings to grant something
- `authOpen` / `authState` — is the capability actually usable

### The limitation

`isSensorAvailable()` returns `false` on any device without a hardware step
counter, and the mini program translates that into a **permission** message. The
message is wrong: `ACTIVITY_RECOGNITION` is already granted, and Alipay's own
cache (`PermissionGateResult.xml`) records `value="1"` for it.

### What the module does

It hooks the 17 classes in the pedometer family and forces boolean query methods
to `true`. The whole gate collapses to one line:

```
FORCE-TRUE PedometerKitBridgeExtension#isSensorAvailable
→ packageStateInfoParam(...) -> {"authOpen":true,"authState":"authed","authType":"sensor", ...}
```

The README's claim that this is "the single most important hook" is literal: with
only this hook, the dialog is gone. Everything in layers 1 and 2 is insurance.

---

## 6. Process and lifecycle

Alipay runs several processes; the module is loaded into each one that matches the
scope, independently:

```
com.eg.android.AlipayGphone              main — the one that matters
com.eg.android.AlipayGphone:push
com.eg.android.AlipayGphone:tools
com.eg.android.AlipayGphone:gpu_process
com.eg.android.AlipayGphone:sandboxed_privilege_process0
com.eg.android.AlipayGphone:widgetProvider
```

Lifecycle inside one process:

```
zygote fork
  └─ framework calls IXposedHookLoadPackage.handleLoadPackage()
       ├─ create ~/.fitrelief.cfg on disk if missing
       ├─ hookPermissions()      (layer 1)
       ├─ hookMockLocation()     (layer 1)
       ├─ hookSensors()          (layer 2, capability)
       ├─ hookSensorListeners()  (layer 2, data)
       ├─ hookPedometer()        (layer 3)
       └─ startControlServer()   (only in main process — port 28600)
```

Two ordering constraints are not obvious and both are load-bearing:

- The module class is loaded **inside a freshly forked zygote process**, before
  the main looper exists. Any `static final Handler` initialised in the class body
  crashes with `ExceptionInInitializerError` → NPE on `Looper.mQueue`. The handler
  must be created lazily.
- Several Alipay processes race to bind `127.0.0.1:28600`. The control server is
  therefore started only when `processName == packageName`; the loser logs
  `control server failed: EADDRINUSE` and is harmless.

---

## 7. Configuration channel

Two paths, same syntax, so the module can be driven whether or not a socket is
available:

| Channel | Path | Works from |
|---|---|---|
| socket | `127.0.0.1:28600` | `adb shell` on the device |
| file | `/data/user/<id>/com.eg.android.AlipayGphone/files/fitrelief.cfg` | anywhere, survives restarts |

```
cadence=178 enabled=1
```

The file path is derived from `Process.myUid() / 100000`, not hardcoded to
`/data/data/...` — that path always resolves to user 0 and would silently feed the
wrong config inside a cloned profile (see [MULTIUSER.md](MULTIUSER.md)).

The module polls the file every second, which is why a `echo > file` takes effect
without a restart.

---

## 8. Source layout

```
module/
├── AndroidManifest.xml        package com.mumu.fitrelief, xposed_init declaration
├── assets/xposed_init         one line: the entry class name
├── src/com/mumu/fitrelief/
│   └── Hook.java              the entire module, ~850 lines
└── stubs/                     hand-written Xposed API declarations (compile-time only)
```

Everything is in one class on purpose. The layers above are *conceptual*
separation enforced by method boundaries (`hookPermissions`, `hookSensors`,
`hookPedometer`), not by packages. Splitting them into a "core" and an "adapter"
tree would require either a large refactor with no behavioural payoff, or a set of
empty abstractions — the reasoning is recorded in
[MODIFICATION_MAP.md](MODIFICATION_MAP.md#why-there-is-no-coreadapter-split).
