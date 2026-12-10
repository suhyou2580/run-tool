# Modification Map

**This is the authoritative document of the project.** It records not *what the
code does* but *why each intervention was placed where it is*, what Android was
doing before we touched it, and what breaks if the assumption changes.

Code tells you what. This file tells you why — and why decides whether a change
is safe.

Every entry follows the same shape:

- **Original mechanism** — how the platform behaves with no module at all
- **The limitation** — what specifically fails
- **Why this hook point** — including the alternatives that were rejected, and why
- **What it changes** — the behavioural delta
- **Side effects** — what gets worse or riskier by doing this
- **Scope** — general Android technique, or Alipay-specific

---

## M1 — `ContextWrapper.checkPermission` family

**Original mechanism.** Android gates dangerous permissions through
`ContextWrapper.checkPermission(String perm)`, which delegates across a binder to
`ActivityManagerService.checkPermission()` in system_server. The answer is
computed in a *different process* from the one asking, from the app's granted
permission set. It cannot be forged by writing a file or a setting.

```java
int checkPermission(String permission, int pid, int uid)
int checkSelfPermission(String permission)
int checkCallingPermission(String permission)
int checkCallingOrSelfPermission(String permission)
int checkComponentPermission(String permission, int pid, int uid, boolean exported)
// …plus seven void methods that throw SecurityException on failure
```

**The limitation.** Not the real gate (see M10), but several call sites branch on
these before ever reaching the pedometer SDK. Answering them removes a class of
"permission denied" short-circuits that every Alipay version present.

**Why this hook point, and not the alternatives.**

- *Hook `ActivityManager.checkPermission`* — impossible. That code runs in
  system_server, a different process and a different SELinux domain. A module in
  the app's process cannot reach it.
- *Hook `ActivityManagerProxy` / `IActivityManager$Stub`* — possible in theory,
  but the proxy is reached through a hidden framework class, and the binder stub
  lives in the system process too.
- *Hook `android.content.ContextImpl`* — the "correct" class, but unreachable:
  it is `@hide`, and LSPosed's legacy bridge does not expose
  `XposedBridge.BOOTCLASSLOADER`, so `Class.forName` inside the module's own class
  loader throws `ClassNotFoundException`. This was the first approach tried and it
  failed in the field.
- *Hook `ContextWrapper`* — **chosen**. It is public API, every call site in an
  app goes through it (an `Activity` *is* a `ContextWrapper`), and it is
  reachable from the module loader.

Two hook shapes are installed over the same class: five `int`-returning methods
are forced to `PERMISSION_GRANTED (0)`, seven `void` methods become no-ops. Both
are needed — `enforcePermission` throwing `SecurityException` terminates a code
path that `checkPermission` merely steers.

**What it changes.** Every permission query made through a `Context` in the
Alipay process reports granted, for every permission, whether or not it is.

**Side effects.**

- The app can no longer detect a genuinely missing permission, so its own error
  handling for denied permissions becomes dead code.
- A app that probes *inconsistently* (e.g. asks twice and compares) can notice
  the answer never changes. Nothing observed does this.

**Scope.** General Android technique. Not Alipay-specific.

---

## M2 — `AppOpsManager` (43 methods)

**Original mechanism.** AppOps is a second, finer gate than permissions. Notably
`OP_MOCK_LOCATION (58)` is what "developer options → select mock location app"
writes, and `OP_STRICT_MODE` / `OP_ACTIVATE_VPN` live here too. All of
`checkOp`, `noteOp`, `startOp`, `finishOp`, `unsafeCheckOp` read from
system_server.

**The limitation.** Location and sensor-related Ops are queried by Alipay's
location stack and by the pedometer SDK's environment check. `OP_MOCK_LOCATION`
returning `MODE_ALLOWED` is a direct "you are spoofing" signal.

**Why this hook point.** Same cross-process argument as M1 — the real state lives
in system_server. `AppOpsManager` is the public client class in the app's process,
so it is the only reachable place.

**What it changes.** `checkOp`/`noteOp`/`startOp` and their `*NoThrow` and
`*Proxy*` variants all answer `MODE_ALLOWED (0)`.

**Side effects.**

- `noteOp` is supposed to *record* usage. Forcing it to return `MODE_ALLOWED`
  without proceeding means some usage stats silently stop being recorded for this
  uid. Harmless here, but it is a real behavioural change, not just a read.
- 43 methods is a wide surface; a missed overload falls back to the real value and
  creates an inconsistency a scanner could flag.

**Scope.** General Android technique.

---

## M3 — `ApplicationPackageManager.checkPermission`

**Original mechanism.** The `PackageManager`-side twin of M1: it checks whether
the *package* declares and holds a permission.

**The limitation.** Some SDK paths ask `getPackageManager().checkPermission(…)`
rather than the `Context` one. Same answer expected, different call site.

**Why this hook point.** It is a separate class from `ContextWrapper`; hooking one
does not cover the other. Cheap insurance.

**What it changes.** Returns `PERMISSION_GRANTED` unconditionally.

**Side effects.** Same as M1.

**Scope.** General Android technique.

---

## M4 — `androidx.core.content.PermissionChecker` / `ContextCompat`

**Original mechanism.** AndroidX's compatibility wrapper. `PermissionChecker`
exists precisely because the framework API changed shape over versions; it
ultimately calls the same `Context` methods.

**The limitation.** Redundant with M1 in principle — but third-party SDKs
(including some of Alipay's) call the AndroidX wrapper directly, and a wrapper
that caches or short-circuits would bypass M1.

**Why this hook point.** Belt-and-braces. Costs three hooks, removes a whole
category of "the SDK asked someone else" surprise.

**What it changes.** Returns `PERMISSION_GRANTED` unconditionally.

**Side effects.** Same as M1 — the app's own denied-permission handling becomes
unreachable, and an app that polls twice and compares would see a constant answer.

**Scope.** General Android technique.

---

## M5 — `Settings.Secure.getString("mock_location")`

**Original mechanism.** `Settings.Secure` is a key/value store in system_server.
Conventionally, an app that has `OP_MOCK_LOCATION` granted *and* is set as the
mock-location provider causes `mock_location` to read `"1"` for that app.

**The limitation.** It is a cheap, no-permission-required spoofing check. Many
anti-cheat routines read it before anything else.

**Why this hook point.** `Settings.Secure.getString(ContentResolver, String)` is
the public read path; the value itself lives in system_server and cannot be
overwritten without root on every read.

**What it changes.** `mock_location` → `"0"`; every other key passes through
untouched.

**Side effects.** If the user genuinely enables a mock-location app, this module
now hides that fact from *the Alipay process only* — the setting itself is
unchanged, so `adb shell settings get` and every other app still see the truth.

**Scope.** General Android technique.

---

## M6 — `getDefaultSensor` / `getSensorList` / `getFullSensorList`

**Original mechanism.** `SensorManager` is a client of `system_server`'s
`SensorService`, which asks the HAL (`/vendor/etc/sensors/hals.conf`). On a real
phone with a pedometer, `getDefaultSensor(TYPE_STEP_COUNTER)` returns a `Sensor`
describing the hardware.

**The limitation.** The emulator HAL advertises 17 sensors — accelerometer, gyro,
magnetometer, orientation, ambient temperature, proximity, light, pressure and
fused variants — and **no** `STEP_COUNTER (19)` or `STEP_DETECTOR (18)`. Verified
with `dumpsys sensorservice`. So any capability probe fails.

**Why this hook point, and not the alternatives.**

- *Patch the HAL* — it is an arm64 `.so` loaded into system_server, not the app
  process. Out of reach for an app-process module, and it would change global
  device behaviour.
- *Patch `hals.conf`* — file is read by the HAL at boot with root; even if
  edited, the HAL would have no driver behind the entry.
- *Hook `SensorManager`* — **chosen**. The public client class in the app's
  process.

The `Sensor` object is built by reflection. `Sensor`'s no-arg constructor is
hidden, and every field must be written directly because there are no setters:

```
mType  mName  mVendor  mHandle  mMaxRange  mResolution  mPower
mMinDelay  mMaxDelay  mFlags  mStringType  mRequiredPermission
```

`mHandle` is the important one and the awkward one: `Sensor.getHandle()` is
`@hide`, so it is read by reflecting the method, then falling back to the
`mHandle` field. A sensor whose handle does not correspond to a real HAL stream is
a lie that the framework can detect — see M9.

**What it changes.** Every query for types 18/19 answers with a plausible
hardware pedometer; `getSensorList(-1)` / `getFullSensorList()` gain the two
entries.

**Side effects.**

- The invented handle is not in the HAL. A registration attempt using it produces
  no callbacks unless M9 intercepts it — which is why M6 and M9 are inseparable.
- A device that lists a step counter but never emits an event is *slightly* more
  suspicious than one that lists none, unless the host's logic is derived from
  acceleration (M8) rather than from the counters themselves.

**Scope.** General Android technique, ported from DragonRun's `SensorHooks`.

---

## M7 — `registerListener` → capture the listener class

**Original mechanism.** `SensorManager.registerListener(listener, sensor, rate)`
registers the app's `SensorEventListener` with `SystemSensorManager`, which is
what causes the HAL's events to be delivered into the app.

**The limitation.** `SensorEvent` objects are created in the system and delivered
by the framework; there is no public constructor, and the fields are allocated
inside the sensor service's native code. There is nothing in the app process to
intercept at the *event* level for events you never sent.

**Why this hook point.** Rather than forge events, hook the *host's own listener
class* and rewrite the values it receives. This is the key inversion of the whole
approach:

> do not inject events nobody sent — modify the events that real hardware already
> sends.

`hookRegisterOn(SensorManager/SystemSensorManager)` intercepts `registerListener`,
takes `args[0].getClass()`, and calls `hookListenerClass()` on it. That class's
`onSensorChanged` is then hooked **on the instance**, so only listeners registered
by the host are affected.

Listeners actually captured in the Alipay process:

```
com.alipay.mobileaix.feature.sensor.SensorFeatureTask            (device fingerprinting)
com.alibaba.ariver.commonability.map.app.core.SensorEventHelper  (mini program accelerometer)
com.loc.ey / com.amap.api.mapcore.util.aa                        (AMap)
```

`SensorEventHelper` being on that list is the difference between "the module fakes
steps" and "the mini program's own accelerometer feed produces a plausible walk".

**What it changes.** Nothing until a listener is registered; then that listener's
`onSensorChanged` receives a rewritten waveform.

**Side effects.**

- Only listeners registered *after* the hook is installed are caught. A listener
  registered during class initialisation before `handleLoadPackage` completes
  would be missed.
- The rewrite is amplitude-based (`cos/sin` on a 1.5 / 3.5 m/s² envelope around
  9.81). Anything that infers *mean* acceleration rather than periodicity still
  sees gravity; anything that computes steps from zero-crossings sees a clean
  cadence.

**Scope.** General Android technique (DragonRun lineage).

---

## M8 — `onSensorChanged` value rewrite

**Original mechanism.** Physics. A phone in a pocket at walking pace produces an
accelerometer trace roughly periodic at 1.6–2.0 Hz, with a vertical component
oscillating around gravity.

**The limitation.** The emulator has no motion at all: values are flat. A
step-counting algorithm fed flat data counts zero steps, and a heuristic that
checks *whether the data looks like walking* sees nothing.

**Why this hook point.** This is the data-level counterpart to M7. The alternative
— synthesising `SensorEvent`s and delivering them via reflection — requires
constructing an instance of a class with no public constructor and mutating
`final` fields, which is fragile across ART versions. Rewriting `values[]` of an
event that already exists is a plain array write.

```java
double t = (SystemClock.elapsedRealtime() - start) / 1000.0;
double phase = 2 * Math.PI * (cadence / 60.0) * t;
values[1] = (float)(Math.cos(phase) * 1.5);       // horizontal
values[2] = (float)(9.81 + Math.sin(phase) * 3.5); // vertical + gravity
```

The phase is computed from wall-clock time, not accumulated per event, so a
dropped event does not desynchronise the waveform.

**What it changes.** Every accelerometer sample delivered to a hooked listener.

**Side effects.**

- Gyroscope and magnetometer are **not** rewritten. A consistency check between
  accelerometer and gyro would find accelerometer "moving" while the device does
  not rotate.
- The waveform is perfectly periodic. Real gait is not; variance-based detectors
  (a common anti-cheat technique) would flag it. Mitigation would be amplitude
  jitter, not implemented.

**Scope.** General technique; the specific choice of 1.5/3.5 envelope came from
DragonRun.

---

## M9 — `registerListenerImpl` for the invented handles

**Original mechanism.** `SystemSensorManager.registerListenerImpl()` is the private
path that actually registers with the sensor service, keyed by sensor handle.

**The limitation.** M6 hands out two sensors whose handles do not exist in the
HAL. Registering them produces silence — worse than not having them, because a
capability probe that then waits for a first event hangs.

**Why this hook point.** It is the narrowest intercept point that can both (a)
recognise the invented handles and (b) prevent a doomed registration from reaching
the service.

**What it changes.** For handles belonging to the invented sensors, the real
registration is skipped and an internal 500 ms ticker drives the listener instead
(+2 steps per tick).

**Side effects.** A listener registered for both a real sensor and a fake one gets
callbacks from two different delivery mechanisms with different timing
characteristics. Nothing observed depends on cross-sensor timing.

**Scope.** General Android technique.

---

## M10 — `PedometerKitBridgeExtension#isSensorAvailable` ← **the actual gate**

**Original mechanism.** Alipay's health SDK exposes a JS↔Java bridge for mini
programs. The mini program calls, in order:

```
getAuthTypesArray()                 -> ["sensor"]
isSensorAvailable(apiContext)       -> false  ← here
packageStateInfoParam(...)          -> {"authState":"unauthed", ...}
```

`packageStateInfoParam` distinguishes two concepts, and this distinction is what
makes the misleading dialog possible:

| Field | Meaning |
|---|---|
| `authCanOpen` | can the user be deep-linked to Settings to grant something |
| `authOpen` / `authState` | is the capability actually usable right now |

**The limitation.** `isSensorAvailable()` returns `false` on any device without a
hardware step counter. The JS layer converts that into
「申请健身运动权限」 — a **permission** message for what is actually a
**capability** absence. The message is not merely unhelpful, it is wrong:
`ACTIVITY_RECOGNITION` is already granted and Alipay's own cache
(`PermissionGateResult.xml`) records `value="1"` for it, calibrated against
CAMERA/READ_SMS which read `2`.

So `pm grant` cannot fix it, which is the single most expensive thing to discover
by trial and error.

**Why this hook point, and not the alternatives.**

- *Hide/replace the dialog* — the dialog is rendered by ariver, Alipay's
  proprietary mini-program engine (see FINDINGS §6). There is no WebView, no
  devtools, and no local JS to patch; the page is served. Not reachable.
- *Answer the Android permission probes harder* (M1–M4) — already done, and it does
  nothing, because the SDK never asks Android about `ACTIVITY_RECOGNITION`.
- *Force `packageStateInfoParam` / `getAuthTypesArray` output* — possible, but it
  means synthesising a JSON blob whose schema would have to be guessed and kept in
  sync.
- *Force `isSensorAvailable` to `true`* — **chosen**. It is the single input the
  SDK derives everything else from. The SDK then produces the correct
  `packageStateInfoParam` itself:

```
FORCE-TRUE PedometerKitBridgeExtension#isSensorAvailable
→ {"authCanOpen":false,"authOpen":true,"authState":"authed","authType":"sensor",
   "extInfo":{"intercept":false,"source":"sensor","status":"authed"}}
```

Note the elegance of `authCanOpen:false` alongside `authState:authed` — the
"can't open Settings" and "already authorised" states coexist correctly, which is
what a real phone with a hardware pedometer reports.

**What it changes.** One boolean, from `false` to `true`, for every caller.

**Side effects.** This makes the SDK believe hardware exists. Anything downstream
that then *waits for real step events* from the SDK will wait forever — which is
exactly why M6–M9 must be active at the same time. This is the coupling that makes
the three layers inseparable in practice even though they are independent in
theory.

**Scope.** **Alipay-specific.** This class name, this method name, this JSON
schema — all belong to Alipay's health SDK. Nothing here transfers to another app.

---

## M11 — the other 16 classes in the pedometer family

**Original mechanism.** The SDK is spread across multiple classes, and different
Alipay versions call different entry points:

```
PedometerKitBridgeExtension           PedometerBridgeExtension (26 methods)
PedometerRemoteApi                    PedometerServiceImpl / PedometerServiceNoOp
PermissionPedometerCompat             PedometerPermissionGuide
PedometerSDK                          SensorPedometer
PedometerStatus$StatusCode            …
```

**The limitation.** Hooking only `PedometerKitBridgeExtension` works for the
version tested. A different build calls `PedometerBridgeExtension` instead, and
silently does nothing.

**Why this hook point.** Rather than chase versions, hook the whole family: for
each class, hook every method whose name looks like a query
(`is*`, `has*`, `check*`, `support*`, `auth*`, `can*`) returning `boolean`, and
force `true`. This is deliberately broad and slightly crude — it is a
version-resilience strategy, not a precise statement of intent.

**What it changes.** Any boolean query on those classes answers `true`.

**Side effects.** A query whose `false` had a legitimate meaning (e.g. "is this a
debug build") now also answers `true`. That is why `looksLikeQuery()` is narrower
than "all booleans" — but it is still a heuristic, and a new SDK version could
legitimately need a `false`.

**Scope.** **Alipay-specific.**

---

## M12 — `isSelfProbeClass` exclusion

**Original mechanism.** Nothing platform-level; this is a self-protection measure
inside M1.

**The limitation.** Alipay's own code calls `checkPermission` on *itself*
constantly. If the module logs and rewrites every call, the log is unusable and
the hook runs hottest exactly where it is least needed.

**Why this hook point.** Filter by caller class name: skip hooks and logging for
classes whose names indicate they are the module's own plumbing or the framework's
internal probes.

**What it changes.** Nothing functionally; it reduces log volume and hook
overhead.

**Side effects.** A genuinely relevant call whose caller class happens to match
the exclusion pattern is ignored. The pattern list is a maintenance burden.

**Scope.** Alipay-specific tuning, though the *idea* is general.

---

## M13 — configuration channel (socket + file)

**Original mechanism.** None — this is module-internal.

**The limitation.** The module needs to be driven from outside the app (cadence,
enable/disable) without rebuilding. Options were considered:

| Channel | Verdict |
|---|---|
| broadcast Intent | requires a receiver registered by the module; visible to the app; easy to spoof |
| `ContentProvider` | heavier; needs manifest entry |
| socket on `127.0.0.1` | simple, but only one process can bind, and Alipay's clones race for it |
| file in the app's data dir | survives restarts, works per-user, but needs correct ownership |

**Why this hook point, and not the alternatives.** The socket is convenient
interactively; the file channel is what actually works reliably, because (a)
several Alipay processes race for port 28600 and (b) inside a cloned profile the
socket would be bound by whichever process won. Keeping both means the same syntax
works whether or not a socket is available.

**What it changes.** One line of text is read every second:

```
cadence=178 enabled=1
```

**Side effects.**

- The file must be `chown`ed to the app's uid inside clones
  (`u10_a54`), otherwise the app cannot read it and the module silently keeps the
  default.
- A 1 s poll means up to 1 s of latency after writing.
- The socket binding failure (`EADDRINUSE`) is expected and logged as an error —
  it looks like a fault but is not.

**Scope.** General technique; the per-user path derivation
(`/data/user/<uid/100000>/`) is what makes it work in clones.

---

## Why there is no core/adapter split

A refactor was considered — extract a general "sensor abstraction layer" and keep
Alipay as one adapter — and rejected. The reasoning matters because it will be
proposed again.

**What is genuinely app-independent** in this module is small:

| Piece | Size | Verdict |
|---|---|---|
| `log()` | ~10 lines | too small to abstract |
| config read (`cfgPath`/`readCfg`/socket) | ~60 lines | could move, no coupling benefit |
| virtual `Sensor` construction | ~60 lines | could move, this one is real Android technique |

That is under 150 of ~850 lines. Everything else — the permission probe list, the
pedometer class names, the JSON contract, the `looksLikeQuery` heuristic, the
listener filters — either names Alipay classes directly or exists *because* Alipay
behaves a certain way.

A core/adapter split would produce:

- an adapter that still contains ~85% of the code, so the "core" is not
  where the value is;
- a set of interfaces whose only implementor is Alipay, i.e. abstraction with no
  second case — the definition of speculative generality;
- two places to change for every behavioural fix instead of one.

**The separation that actually pays is documentation, not packages.** The three
methods `hookPermissions`, `hookSensors`, `hookPedometer` already mark the
boundaries, and this document records what each of them assumes. That is what a
future port needs; a directory tree would not add information.

If a second app is ever targeted, the right move is: copy `Hook.java`, delete the
layers that do not apply, and keep this document as the reference for *why* each
remaining layer was placed where it was.
