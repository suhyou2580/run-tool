# Hiding an independent app from a target's package scan

Applies when you run a standalone tool — a location spoofer, a proxy, a
macro recorder — and the target app decides whether to trust the session by
asking **what else is installed**.

Alipay does this. Its risk engine is native (`libsgmain`) and queries the
system's package list; a package whose name appears on a blocklist is enough
to make a login fail with a misleading "连接失败，请确认网络设置" (measured: see
[FINDINGS.md](FINDINGS.md) §4 — the network was healthy, six TLS sockets
established, and the server still refused).

The tool in `third-party/locationspoofer-1.35/` does **not** cover this layer. Its
`hookAntiDetection()` (inside the single 278 KB `LocationHooker.kt`, line ~367) hides
the *use* of mock location — AppOps answers, `Settings.Secure.mock_location`,
`checkPermission` — but it never hides its own package name. That gap is what this
document fills.

---

## 1. What the target can actually see

All of these are ordinary, unprivileged `PackageManager` calls. No root, no
special permission — any app can enumerate every installed app.

| Surface | Call | Leaks |
| --- | --- | --- |
| full list | `getInstalledPackages(int flags)` | every package name, version, signature, installer |
| full list (33+) | `getInstalledPackages(int, int)` | same |
| applications | `getInstalledApplications(int)` | package name + `sourceDir` path |
| single lookup | `getPackageInfo(String, int)` | throws `NameNotFoundException` when absent |
| single lookup (33+) | `getPackageInfo(String, PackageInfoFlags)` | same |
| application info | `getApplicationInfo(String, int)` | `sourceDir`, `dataDir`, `uid` |
| uid mapping | `getPackagesForUid(int)` | which packages belong to a uid |
| uid lookup | `getPackageUid(String, int)` | uid of a package |
| intent queries | `queryIntentActivities` / `queryIntentServices` / `queryIntentReceivers` / `queryBroadcastReceivers` / `resolveActivity` | any app that registers an intent |
| launch intent | `getLaunchIntentForPackage(String)` | null when absent |
| installer | `getInstallerPackageName(String)` / `getInstallSourceInfo(String)` | where it came from (sideload is itself a signal) |
| running processes | `ActivityManager.getRunningAppProcesses()` | live package names |
| running services | `getRunningServices(int)` | ditto |

A serious scanner hits **all of them** and cross-checks: if
`getInstalledPackages` omits a name but `getPackageInfo` returns it, the app is
lying and that is itself a detection.

**So you must answer consistently at every surface, or not answer at all.**

---

## 2. Four layers, weakest to strongest

| Layer | Method | Effort | Defeats |
| --- | --- | --- | --- |
| L1 | change the application id | low | naive exact-name blocklists only |
| L2 | LSPosed's own module hiding | none | the LSPosed Manager listing, nothing else |
| L3 | **hook `PackageManager` inside the target process** | medium | everything in §1 |
| L4 | Zygisk/native, unmap the module from the target | high | L3 plus native-level maps inspection |

**L1 is close to useless.** An APK's signing certificate does not change when
you rename its package. Blocklists that matter key on the certificate hash or on
a set of behaviour fingerprints, not just the name. Renaming also breaks your own
upgrade path and any per-package settings.

**L2 is not what people think it is.** Vector/LSPosed can hide a module from its
own manager UI; that does nothing for `PackageManager`.

**L3 is the real answer** and is what the code below implements.

**L4 is only worth it** if the target also inspects `/proc/self/maps` looking for
your module's native libraries. Java-level hooks cannot hide that, because the
mapping is created by the loader before your hook runs.

---

## 3. Reference implementation (L3)

Drop this into an existing Xposed module (FitRelief's `Hook.java` already
installs hooks this way). It is plain Java against the Xposed API, no
dependencies.

```java
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** Packages that must become invisible to the target app. */
private static final Set<String> HIDDEN = new HashSet<>(Arrays.asList(
        "com.suseoaa.locationspoofer.fork",   // the fork actually installed
        "com.suseoaa.locationspoofer",
        "com.vincenthzr.locationspoofer",     // upstream id
        "io.github.amahteru.locationspoofer"  // another fork
));

private static String pkgOf(Object o) {
    if (o instanceof PackageInfo)     return ((PackageInfo) o).packageName;
    if (o instanceof ApplicationInfo) return ((ApplicationInfo) o).packageName;
    return String.valueOf(o);
}

private static boolean hidden(Object o) {
    return HIDDEN.contains(pkgOf(o));
}

private static void hookPackageManager(ClassLoader cl) {
    Class<?> apm = findClass("android.app.ApplicationPackageManager", cl);
    if (apm == null) return;

    // --- 1. full lists: drop our entries -------------------------------------
    for (String m : new String[]{"getInstalledPackages", "getInstalledApplications"}) {
        hookAllMethods(apm, m, new XC_MethodHook() {
            @Override protected void afterHookedMethod(MethodHookParam p) {
                Object r = p.getResult();
                if (r instanceof List) {
                    ((List<?>) r).removeIf(Hook::hidden);   // static helper, see note
                }
            }
        });
    }

    // --- 2. single lookups: pretend it is not installed ----------------------
    try {
        hookAllMethods(apm, "getPackageInfo", new XC_MethodHook() {
            @Override protected void beforeHookedMethod(MethodHookParam p) {
                if (p.args[0] instanceof String && HIDDEN.contains(p.args[0])) {
                    p.setThrowable(new PackageManager.NameNotFoundException(
                            "Package " + p.args[0] + " not found"));
                }
            }
        });
        hookAllMethods(apm, "getApplicationInfo", new XC_MethodHook() {
            @Override protected void beforeHookedMethod(MethodHookParam p) {
                if (p.args[0] instanceof String && HIDDEN.contains(p.args[0])) {
                    p.setThrowable(new PackageManager.NameNotFoundException(
                            "Application " + p.args[0] + " not found"));
                }
            }
        });
    } catch (Throwable t) { log("pkg lookup hooks failed: " + t); }

    // --- 3. uid -> packages ---------------------------------------------------
    try {
        hookAllMethods(apm, "getPackagesForUid", new XC_MethodHook() {
            @Override protected void afterHookedMethod(MethodHookParam p) {
                Object r = p.getResult();
                if (r instanceof String[]) {
                    Object[] kept = Arrays.stream((String[]) r)
                            .filter(n -> !HIDDEN.contains(n)).toArray();
                    p.setResult(Arrays.copyOf(kept, kept.length, String[].class));
                }
            }
        });
    } catch (Throwable t) { log("getPackagesForUid hook failed: " + t); }

    // --- 4. uid lookup: report "not installed" (-1) --------------------------
    try {
        hookAllMethods(apm, "getPackageUid", new XC_MethodHook() {
            @Override protected void beforeHookedMethod(MethodHookParam p) {
                if (p.args[0] instanceof String && HIDDEN.contains(p.args[0])) p.setResult(-1);
            }
        });
    } catch (Throwable t) { log("getPackageUid hook failed: " + t); }

    // --- 5. intent queries: filter resolved components -----------------------
    for (String m : new String[]{"queryIntentActivities", "queryIntentServices",
                                 "queryIntentReceivers", "queryBroadcastReceivers"}) {
        hookAllMethods(apm, m, new XC_MethodHook() {
            @Override protected void afterHookedMethod(MethodHookParam p) {
                Object r = p.getResult();
                if (r instanceof List) {
                    ((List<?>) r).removeIf(res -> {
                        try {
                            Object ai = res.getClass().getField("activityInfo").get(res);
                            Object pi = ai.getClass().getField("packageName").get(ai);
                            return HIDDEN.contains(pi);
                        } catch (Throwable ignored) { return false; }
                    });
                }
            }
        });
    }

    // --- 6. launch intent / installer ----------------------------------------
    hookAllMethods(apm, "getLaunchIntentForPackage", new XC_MethodHook() {
        @Override protected void beforeHookedMethod(MethodHookParam p) {
            if (p.args[0] instanceof String && HIDDEN.contains(p.args[0])) p.setResult(null);
        }
    });

    // --- 7. running processes / services -------------------------------------
    Class<?> amCls = findClass("android.app.ActivityManager", cl);
    if (amCls != null) {
        hookAllMethods(amCls, "getRunningAppProcesses", new XC_MethodHook() {
            @Override protected void afterHookedMethod(MethodHookParam p) {
                Object r = p.getResult();
                if (r instanceof List) {
                    ((List<?>) r).removeIf(proc -> {
                        try {
                            Object names = proc.getClass().getField("pkgList").get(proc);
                            if (names instanceof String[]) {
                                for (String n : (String[]) names) if (HIDDEN.contains(n)) return true;
                            }
                        } catch (Throwable ignored) { }
                        return false;
                    });
                }
            }
        });
    }
}
```

Notes on the code:

- `hookAllMethods` matches every overload, which is what you want here: the
  API 33+ variants take a `PackageInfoFlags` object instead of an `int`, and
  hooking only the old signature leaves the new one open.
- `getPackageInfo` must **throw**, not return null. Callers branch on the
  exception; returning null produces an NPE inside the target and is a louder
  signal than doing nothing.
- Always `try/catch` each group separately. On some ROMs one of these methods is
  absent and an uncaught `NoSuchMethodError` kills the whole hook installation.
- Hook only when the module is active for this package — gate on your own config
  so the list is not hidden from *your* own management UI.

---

## 4. Verifying the hide

From a shell in the target's context (or with a throwaway Xposed test module):

```bash
# before
adb shell "dumpsys package com.eg.android.AlipayGphone | grep -c suseoaa"   # not useful
# the real check is inside the target process:
#   getPackageManager().getPackageInfo("com.suseoaa.locationspoofer.fork", 0)
#     -> NameNotFoundException                           (expected after the hook)
#     -> PackageInfo object                              (the hook is not active)
```

Practical verification without writing a test app: add a temporary log line in
your `afterHookedMethod` that records the list size before and after filtering.
If the two differ by exactly your hidden-package count, the hook is live.

Cross-check consistency — this is where naive implementations fail:

```
getInstalledPackages()     -> must NOT contain the name
getPackageInfo(name)       -> must throw
getPackageUid(name)        -> must return -1
getPackagesForUid(uid)     -> must not contain the name
queryIntentActivities()    -> must not return a component from it
```

If any one of them disagrees, a scanner that cross-checks has found you.

---

## 5. What this cannot hide

| Signal | Why it survives |
| --- | --- |
| app was installed at all | `/data/app/<pkg>-<hash>/` still exists; invisible to an unprivileged app, but visible to anything with root |
| native maps | `/proc/self/maps` contains your module's `.so`; the loader maps it before any Java hook runs — L4 only |
| uid anomalies | if the target knows the uid and finds no packages for it, the mismatch is itself a signal |
| behaviour | a spoofed location consistent with *no* sensor history, or a run completed at 30 km/h, is a stronger signal than any package list |
| server-side history | once an account has been flagged, the session is suspect regardless of what the client reports |

Package hiding removes one input from the risk engine. It does not make a
flagged account clean, and it does not fix a session that already failed.

---

## See also

- [`FINDINGS.md`](FINDINGS.md) §4 — what the native risk control actually did
- [`../third-party/locationspoofer-1.35/SOURCE.md`](../third-party/locationspoofer-1.35/SOURCE.md) — the reference implementation of the layer *below* this one (hiding the use of mock location)
- [`MULTIUSER.md`](MULTIUSER.md) — scopes inside cloned profiles, a different kind of "invisible"
