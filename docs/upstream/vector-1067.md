# Vector #1067 — multi-user / cloned-profile scope drop

Field report for [JingMatrix/Vector #1067](https://github.com/JingMatrix/Vector/issues/1067).

Verified on **Vector 2.2 (3120-7afa2b83, API 102)** / Android 15 (SDK 35) / MuMu emulator (x86_64) / KernelSU 3.2.5 + Zygisk Next, with two Android users: `0` and `10` (`nemu_multi_user_10`, the emulator's app-clone feature).

The issue's description matches observation exactly, including the `holders` gate. Below is the reproduction plus a workaround that works today.

## Symptom

Writing user 10 into a module's scope succeeds and is visible:

```
$ /data/adb/lspd/cli scope ls com.mumu.fitrelief
APP_PACKAGE                  USER_ID
com.eg.android.AlipayGphone  0
com.eg.android.AlipayGphone  10        <- stored
```

The clone process (uid `1010054`) reaches the bridge, so the injection entry point is fine:

```
VectorZygiskBridge onTransact: action=GET_BINDER, callerUid=1010054   (x5)
```

But the daemon never loads any module for that uid. Every load line is user 0 (`10054`):

```
$ grep -cE "1010054.*Loading legacy module com.mumu.fitrelief" verbose_*.log
0
$ grep "Loading legacy module com.mumu.fitrelief" verbose_*.log | tail -3
[ ... 10054: 4608: 4608 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ ... 10054: 4632: 4632 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ ... 10054: 6119: 6119 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
```

Note that `GET_BINDER, callerUid=<clone uid>` is **not** proof of a load — it happens even when the module is skipped.

## Workaround: install the module into the target user, then reboot

This corresponds to the issue's "unless the module is redundantly installed inside that profile".

```bash
adb shell pm install-existing --user 10 com.mumu.fitrelief
adb shell pm install-existing --user 10 com.suseoaa.locationspoofer.fork
adb reboot
```

After the reboot all five clone processes load the module:

```
[ 1010054: 13549: 13549 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14014: 14014 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14037: 14037 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14099: 14099 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14318: 14318 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
```

The module's own per-user paths work too (it derives `/data/user/<id>/...` from `Process.myUid()`):

```
FitRelief: cfg <- cadence=178 enabled=1   => cadence=178.0 enabled=true
```

## Two rough edges worth fixing with #1067

**1. `cli scope set` silently truncates to one entry.**

```
$ sh /data/adb/lspd/cli scope set com.mumu.fitrelief "com.eg.android.AlipayGphone/0,com.eg.android.AlipayGphone/10"
Successfully overwrote scope for com.mumu.fitrelief (1 apps).
$ sh /data/adb/lspd/cli scope ls com.mumu.fitrelief
com.eg.android.AlipayGphone  0
```

The second entry is dropped and the pre-existing user 10 row is **deleted**. Multi-user scopes must be built with one `scope add` per user.

**2. `pm install-existing --user N` only takes effect after a full reboot.**

`holders` appears to be fixed when `vectord` starts. `cli modules disable` + `enable` plus `force-stop` of the target is not sufficient; only a reboot rebuilds it.

## Related observations

- `am switch-user 10` always fails on these ROMs (`Failed to switch to user 10`); only `am start --user 10` brings the profile forward. This matches [dixueshizi/crossspace](https://github.com/dixueshizi/crossspace), which documents the same limitation for ColorOS clone spaces.
- Launching the Vector Manager as user 10 shows *"Vector 未运行"* because it needs `su` to reach `/data/adb/lspd/cli` and KernelSU authorises per uid (`/data/adb/ksu/.allowlist` is binary). This is UI-only: injection is unaffected, as the daemon log shows. Configuring scopes from user 0's manager or via the CLI works.
- `pm uninstall --user 10 <pkg>` keeps the shared APK in `/data/app`, reassigns no uid and leaves `android_id` unchanged, i.e. it is "clear data + first run", not a clean install. Useful to know when testing profile behaviour.

If the fix for #1067 lands, items 1 and 2 above should disappear along with the `holders` gate. I can supply full `verbose_*.log` and `logcat -s FitRelief` captures if useful.
