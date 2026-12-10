# Multi-user / cloned profiles

Emulator "app clones" (MuMu's 分身, ColorOS 多开, etc.) are not a separate package name — they are **additional Android users**. On MuMu a clone shows up as:

```
$ adb shell pm list users
Users:
    UserInfo{0:机主:4c13} running
    UserInfo{10:nemu_multi_user_10:1030} running
```

The cloned Alipay then runs as uid `1010054` (user 10) instead of `10054` (user 0). Everything the module needs has to be re-established per user, and there is one non-obvious extra step.

## Four steps, all required

```bash
U=10
P=com.eg.android.AlipayGphone

# 1. permissions are per-user and are NOT inherited
pm grant --user $U $P android.permission.ACTIVITY_RECOGNITION
pm grant --user $U $P android.permission.BODY_SENSORS
cmd appops set --user $U $P ACTIVITY_RECOGNITION allow

# 2. scope: use "scope add", never "scope set"
sh /data/adb/lspd/cli scope add com.mumu.fitrelief $P/$U
sh /data/adb/lspd/cli scope add com.suseoaa.locationspoofer.fork $P/$U

# 3. the module itself must be installed INTO that user
pm install-existing --user $U com.mumu.fitrelief
pm install-existing --user $U com.suseoaa.locationspoofer.fork

# 4. full reboot — the holders cache is only rebuilt at daemon start
adb reboot
```

Start the clone (note: `am switch-user` always fails on these ROMs, only `am start --user` works):

```bash
am start-user 10
am start --user 10 -n com.eg.android.AlipayGphone/com.eg.android.AlipayGphone.AlipayLogin
```

Verify — uid must be `1010xxx` and modules must load:

```bash
adb shell ps -A -o PID,UID,ARGS | grep AlipayGphone
adb shell "logcat -d -s FitRelief | grep -E 'loading into|cfg <-'"
adb shell "grep -c '1010054.*Loading legacy module com.mumu.fitrelief' /data/adb/lspd/log/verbose_*.log"
```

## Why step 3 exists

Reading `ConfigCache.kt` from Vector, the scope check is effectively:

```kotlin
if (userId !in holders) return@forEach    // holders = users the module is installed for
```

So a scope row naming user 10 is **silently dropped** while the module is installed only for user 0. That behaviour is tracked upstream as [JingMatrix/Vector #1067](https://github.com/JingMatrix/Vector/issues/1067):

> `ConfigCache.kt line 368`: `if (userId !in holders) return@forEach` drops any scope row targeting another profile **unless the module is redundantly installed inside that profile**.

Before step 3, the daemon log contains only user 0:

```
[ 10054: 4608: 4608 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 10054: 4733: 4733 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
$ grep -c "1010054.*Loading legacy module com.mumu.fitrelief" verbose_*.log
0
```

After step 3 + reboot, all five clone processes load it:

```
[ 1010054: 13549: 13549 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14014: 14014 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14037: 14037 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14099: 14099 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
[ 1010054: 14318: 14318 V/VectorLegacyBridge ] Loading legacy module com.mumu.fitrelief ...
```

The clone process does reach the bridge even without step 3 (it logs `VectorZygiskBridge onTransact: action=GET_BINDER, callerUid=1010054`), which is why "GET_BINDER has the right uid" is *not* proof that the module loaded.

## Two traps

**`cli scope set` destroys other users' rows.**

```
$ sh /data/adb/lspd/cli scope set com.mumu.fitrelief "com.eg.android.AlipayGphone/0,com.eg.android.AlipayGphone/10"
Successfully overwrote scope for com.mumu.fitrelief (1 apps).
$ sh /data/adb/lspd/cli scope ls com.mumu.fitrelief
com.eg.android.AlipayGphone  0
```

It parses only the first entry and drops the rest. Use `scope add` once per user.

**`pm install-existing --user N` does not take effect immediately.** `holders` is fixed when `vectord` starts. `cli modules disable/enable` plus `force-stop` of the target app is not enough — reboot.

## Per-user file paths

`/data/data/<pkg>` always resolves to **user 0**, so a module that hardcodes it reads the wrong file inside a clone. Derive the path from the process uid:

```java
int uid    = android.os.Process.myUid();
int userId = uid / 100000;
String cfg = "/data/user/" + userId + "/com.eg.android.AlipayGphone/files/fitrelief.cfg";
```

Feed the clone its own config:

```bash
adb shell "echo 'cadence=178 enabled=1' > /data/user/10/com.eg.android.AlipayGphone/files/fitrelief.cfg"
adb shell "chown u10_a54:u10_a54 /data/user/10/com.eg.android.AlipayGphone/files/fitrelief.cfg"
adb shell "chmod 644 /data/user/10/com.eg.android.AlipayGphone/files/fitrelief.cfg"
```

The socket channel (`127.0.0.1:28600`) is global but only one process can bind it, so inside clones rely on the file channel or make the server bind only in the main process.

## The Vector Manager inside a clone

Launching the manager as user 10 shows *"Vector 未运行"* — it needs `su` to reach `/data/adb/lspd/cli`, and KernelSU authorises per uid (`/data/adb/ksu/.allowlist` is a binary file, not text). That is a **UI-only** limitation: zygisk injection does not depend on it, as the daemon log above shows. Configure scopes from user 0's manager or the CLI instead.

## Uninstalling a module from a clone

```bash
sh /data/adb/lspd/cli scope rm com.mumu.fitrelief com.eg.android.AlipayGphone/10
pm uninstall --user 10 com.mumu.fitrelief
pm uninstall --user 10 org.matrix.vector.manager
```

Note `pm uninstall --user 10 <pkg>` removes that user's data and install record but **keeps the shared APK** in `/data/app`, reassigns no uid, and leaves `android_id` unchanged — it is equivalent to "clear data + first run", not a clean install.
