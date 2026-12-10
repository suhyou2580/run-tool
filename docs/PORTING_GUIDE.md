# Porting Guide

How to take this module to a different app.

Written from the Alipay case, so it describes a method that has been walked
once. Where a step is Alipay-specific, it says so.

Read [MODIFICATION_MAP.md](MODIFICATION_MAP.md) first — it explains why each layer
was placed where it was, which is the part that does not transfer.

---

## 0. Decide whether to port at all

Before writing a line, classify the blocking mechanism. The answer determines
whether this project is even the right shape.

| What you observe | Likely layer | This module helps? |
|---|---|---|
| The system permission dialog appears, and "go to Settings" actually leads to the right toggle | real Android permission | **no** — grant it |
| Settings shows the permission as allowed, but the app still refuses | app-level check (permission probe or SDK) | **yes**, M1–M5 |
| The app's own styled dialog appears (not a system dialog) | definitely app-level | **yes** |
| The app asks for something no phone has (a capability, not a permission) | capability check | **yes**, M6–M11 |
| The app fails after working, with a network/verification message, while the network is demonstrably fine | server-side risk control | **no** — see [FINDINGS.md](FINDINGS.md) §4 |
| A camera/liveness prompt appears | server-side identity check | **no** — unless the app offers a password fallback (Alipay does) |

The single most useful early test: **does the dialog say "permission" when the
permission is already granted?** If yes, you are in M10 territory — an SDK
translating a capability gap into permission language — and that is where the
effort belongs.

---

## 1. Static pass: find the classes

Goal: a candidate list of classes and methods that could be the decision point.

```bash
# pull the dex files out of the installed APK
adb shell "APK=\$(pm path <target.pkg> | cut -d: -f2); \
  mkdir -p /data/local/tmp/dex && cd /data/local/tmp/dex && \
  unzip -o \"\$APK\" 'classes*.dex' >/dev/null"

# harvest strings that look like the domain
adb shell "cd /data/local/tmp/dex && cat *.dex | strings \
  | grep -oE 'com/[a-z0-9_]+/[A-Za-z0-9/_\$]*(Sensor|Pedometer|Permission|Health|Step)[A-Za-z0-9/_\$]*' \
  | sort -u"
```

For the Alipay case this surfaced `PedometerKitBridgeExtension`,
`PedometerServiceNoOp`, `PedometerRemoteApi`, `PermissionPedometerCompat` and
thirteen more. The pattern to search for is **domain words, not package names** —
you do not yet know which package is responsible.

What this cannot tell you: which of the candidates is actually on the failing
path. That is step 2.

---

## 2. Dynamic pass: hook everything plausible, log the answers

The technique that worked: install a hook on **every** candidate class — all
methods, not a chosen few — and log `class#method(args) -> result`. Then reproduce
the failure once and read the log.

```java
for (String cn : CANDIDATES) {
    Class<?> c = XposedHelpers.findClassIfExists(cn, lpparam.classLoader);
    if (c == null) continue;
    for (Method m : c.getDeclaredMethods()) {
        try { XposedBridge.hookAllMethods(c, m.getName(), new XC_MethodHook() {
            @Override protected void afterHookedMethod(MethodHookParam p) {
                log(m.getName() + " -> " + p.getResult());
            }
        }); } catch (Throwable ignored) { }
    }
}
```

Three rules for this pass, each learned the hard way:

- **Use `lpparam.classLoader`, never `Class.forName`.** The app's classes live in
  the app's loader. `Class.forName` in the module's own loader will not find them,
  and the hidden framework classes (`ContextImpl`) are not reachable at all — see
  M1 in the modification map.
- **Hook `hookAllMethods`, not one signature.** Overloads diverge across API
  levels (`getPackageInfo(String,int)` vs `(String,PackageInfoFlags)` on 33+).
- **Wrap each hook in `try/catch`.** One `NoSuchMethodError` aborts the whole
  installation loop and you lose the rest of the log.

Read the log for **the first `false` / `0` / `null` on a method whose name looks
like a question** (`is*`, `has*`, `can*`, `check*`, `support*`). In the Alipay
case it was `isSensorAvailable -> false`, and forcing only that one value to `true`
cleared the dialog entirely.

---

## 3. Locate the decision, not the symptom

The symptom is the dialog. The decision is the value that caused it. They are
usually several calls apart.

Useful discriminator: **force the candidate result and see whether the symptom
changes.** If forcing `isSensorAvailable` removes the dialog, you found the gate.
If it changes nothing, you found a bystander.

If the symptom moves but does not disappear, you found an upstream input — for
Alipay there were three such layers (probe → capability → SDK), and only the third
one mattered.

---

## 4. What transfers, what must be rewritten

| Layer | Transfers? | Notes |
|---|---|---|
| M1–M5 permission/AppOps/Settings probes | **yes, verbatim** | pure Android, no app knowledge |
| M6–M9 sensor existence + waveform | **yes, verbatim** | Android-side technique; the cadence envelope is arbitrary |
| M10–M11 SDK decision points | **no** | class names, method names, return semantics, JSON schema are all app-specific |
| M12 self-probe filter | **tune** | patterns are app-specific, idea is not |
| M13 config channel | **yes, verbatim** | but re-derive the target's data dir |

The practical port is therefore: keep `hookPermissions`, `hookMockLocation`,
`hookSensors`, `hookSensorListeners` as they are; rewrite `hookPedometer` against
the new target's class names; re-run step 2 to find those names.

---

## 5. Traps that will cost you a day each

**Multi-process.** An app with several processes loads the module into each one
independently. The decision may be made in a non-main process. Alipay has six; the
pedometer hook fires in all of them, but the control server binds only in the main
one.

**Class loader.** Covered above, but it is the most common single failure:
`findClass("android.content.ContextImpl", lpparam.classLoader)` returns `null` in
a LSPosed legacy module, because the bridge does not expose `BOOTCLASSLOADER`.

**Static initialisers run in a forked zygote.** No main looper exists yet. A
`static final Handler` in the class body throws
`ExceptionInInitializerError` → NPE on `Looper.mQueue`. Create handlers lazily.

**Install path changes invalidate the daemon cache.** After `adb install -r`, the
APK moves to a new `/data/app/~~<hash>==` directory and lspd's cached `apk_path`
goes stale; `force-stop` is not enough. `adb reboot`.

**Obfuscation.** If step 1 returns nothing useful, the target is obfuscated and
the class names are meaningless. Then you cannot search by name; you hook by
*shape* — e.g. "all classes with a method returning `boolean` that is called from
the mini program's bridge" — which is far more work. Consider whether the
capability layer (M6–M9) alone solves it.

**Native detection.** If the target's security SDK is native (Alipay's
`libsgmain`), it reads `/proc/self/maps` and `/proc/self/mounts` and will see your
module regardless of any Java hook. See [ENV-HIDING.md](ENV-HIDING.md) for what can
and cannot be addressed.

**A "permission" message that is not about permission.** This is the trap the whole
project exists to document. Trust the platform, not the dialog: verify the
permission state independently (`dumpsys package`, the app's own cache) before
believing the message.

---

## 6. Verifying a port

Minimum bar — all four must hold:

```bash
# 1. the module reaches the process
adb shell "logcat -d -s FitRelief | grep 'loading into'"

# 2. every intended hook installed
adb shell "logcat -d -s FitRelief | grep -E 'hooked|hooked into'"

# 3. the decision actually fired
adb shell "logcat -d -s FitRelief | grep -E 'FORCE-TRUE|<your gate method>'"

# 4. the app's own state changed, not just your log
#    e.g. the SDK now reports authed, or the dialog no longer appears
```

Step 4 is the one that matters. A log line saying `FORCE-TRUE X` proves your hook
ran, not that the app's behaviour changed. For Alipay the proof was the SDK's own
output flipping to `"authState":"authed"` — the app telling us it believed the
change.

Then walk the whole user flow once, in a clean profile, and note every place the
app inserts something (ads, interstitials, re-auth prompts) that a scripted path
would trip over. Alipay inserted a full-screen promo directly on top of the
check-in button; a hardcoded tap lands on the ad and navigates away. That is why
[`tools/ocr-find.ps1`](../tools/ocr-find.ps1) exists — locate by text, not by
remembered coordinates.
