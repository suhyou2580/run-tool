# Findings

Everything below was measured on a live install, not inferred. Commands are the ones that produced the evidence.

Environment: MuMu emulator, Android 15 (SDK 35, x86_64), KernelSU 3.2.5, Zygisk Next, Vector 2.2 (3120, API 102), target `com.eg.android.AlipayGphone`.

---

## 1. The dialog is not about Android permissions

The mini program says the permission is missing. It is not.

```bash
# system permission
adb shell dumpsys package com.eg.android.AlipayGphone | grep ACTIVITY_RECOGNITION
#   android.permission.ACTIVITY_RECOGNITION: granted=true, flags=[USER_SET|...]

# Settings UI: App → Alipay → Permissions → 「身体活动」 sits in the "Allowed" group

# Alipay's own cache
adb shell cat /data/data/com.eg.android.AlipayGphone/shared_prefs/PermissionGateResult.xml
#   <int name="GrantStatus_android.permission.ACTIVITY_RECOGNITION" value="1" />
#   -> 1 means granted; calibrate against values that read 2:
#      CAMERA=2, READ_CONTACTS=2, READ_SMS=2, RECORD_AUDIO=2   (all denied in Settings)
#      ACCESS_FINE_LOCATION=1, POST_NOTIFICATIONS=1             (all allowed in Settings)
```

Independent confirmation that Alipay never even asks Android: with `ContextWrapper`, `AppOpsManager` (43 methods), `ApplicationPackageManager`, `PermissionChecker` and `ContextCompat` all hooked and logging, the process's own probes look like this —

```
PROBE ...#checkPermission :: android.permission.READ_CONTACTS
PROBE ...#checkPermission :: android.permission.ACCESS_WIFI_STATE
PROBE ...#checkCallingOrSelfPermission :: android.permission.READ_DEVICE_CONFIG
PROBE ...#checkCallingOrSelfPermission :: android.permission.WRITE_SECURE_SETTINGS
```

`ACTIVITY_RECOGNITION` never appears. Conclusion: `pm grant` is the wrong lever, which is why re-granting, revoking, process restarts and app data resets all changed nothing.

## 2. The gate is `PedometerKitBridgeExtension#isSensorAvailable`

Class names come from statically scanning the 21 dex files:

```bash
adb shell "APK=\$(pm path com.eg.android.AlipayGphone | cut -d: -f2); \
  cd /data/local/tmp; mkdir -p ali_ex; unzip -o \"\$APK\" -d ali_ex 'classes*.dex'"
adb shell "cd /data/local/tmp/ali_ex && cat *.dex | strings \
  | grep -oE 'com/alipay[A-Za-z0-9/_\$]*[Pp]edometer[A-Za-z0-9/_\$]*' | sort -u"
```

Hook every method of 17 classes from that family, log the call and its result, and force `false` → `true` for any `boolean` whose name looks like `is*/has*/check*/support*/auth*`. What the run then shows:

```
PED PedometerKitBridgeExtension#getAuthTypesArray(JSONArray,"") -> ["sensor"]
PED PedometerKitBridgeExtension#isSensorAvailable(DefaultApiContext) -> false
FORCE-TRUE PedometerKitBridgeExtension#isSensorAvailable
PED PedometerKitBridgeExtension#packageStateInfoParam(...) -> {
      "authCanOpen":false,"authOpen":true,"authState":"authed","authType":"sensor",
      "extInfo":{"intercept":false,"source":"sensor","status":"authed"}}
```

`authState` flips to `authed`, the dialog stops appearing, and the mini program continues to the run page. The one-line summary:

> The emulator has no step counter → Alipay's SDK reports the sensor as unavailable → ariver translates that into "the user has not granted the fitness permission" → the mini program shows a misleading permission prompt.

Supporting evidence from the system side: `dumpsys sensorservice` lists 17 sensors and **no `android.sensor.step_counter(19)` / `step_detector(18)`**, while the Alipay process is a client of the accelerometer (`com.alipay.mobileaix.feature.sensor.SensorFeatureTask`).

## 3. Cadence takeover works, and covers the mini program's own listener

Adapted from DragonRun: hook `registerListener` on `SensorManager` / `SystemSensorManager`, take the class of the `SensorEventListener` argument, hook **that class's** `onSensorChanged`, and rewrite `SensorEvent.values` in place.

```java
double t = (SystemClock.elapsedRealtime() - mockStart) / 1000.0;
double f = cadence / 60.0;
double phase = 2 * Math.PI * f * t;
e.values[1] = (float)(Math.cos(phase) * 1.5);
e.values[2] = (float)(9.81 + Math.sin(phase) * 3.5);
```

Listeners captured inside the Alipay process:

```
onSensorChanged hooked: com.alipay.mobileaix.feature.sensor.SensorFeatureTask
onSensorChanged hooked: com.alibaba.ariver.commonability.map.app.core.SensorEventHelper
onSensorChanged hooked: com.loc.ey
onSensorChanged hooked: com.amap.api.mapcore.util.aa
```

`SensorEventHelper` is the mini program's accelerometer path, so the container itself is feeding on the rewritten waveform.

The synthetic step-counter sensor (for `getSensorList(19)` probes) is separate: build a `Sensor` through its declared no-arg constructor, inject `mType/mName/mVendor/mHandle/mMaxRange/mResolution/mPower/mMinDelay/mMaxDelay/mFlags/mStringType/mRequiredPermission`, and hand it out. Registration for those fake handles is intercepted and served by an internal ticker (+2 steps / 500 ms), because the handles do not exist in the HAL.

## 4. Alipay's risk control is native, and it is what breaks a fresh login

After the permission gate is solved, a **fresh login** inside an emulator fails with a misleading message too:

> 连接失败，请确认网络设置

Measured facts, all pointing away from the network:

```bash
# device side, fully healthy
adb shell dumpsys connectivity | grep "Active default network"
#   Active default network: 100 ... WIFI CONNECTED ... IS_VALIDATED
adb shell ping -c2 223.5.5.5            # 0% packet loss, 14 ms
adb shell ping -c1 www.baidu.com        # resolves to www.a.shifen.com, 41 ms
adb shell ping -c1 mclient.alipay.com   # 12.9 ms

# the clone process is actually connected
adb shell ss -tnp | grep AlipayGphone
#   ESTAB 0 0 10.0.2.15:32968 -> 110.76.16.39:443  users:(("id.AlipayGphone",pid=7871,fd=146))
#   ... six established TLS sockets

# A/B: with the module disabled the error is identical
adb shell sh /data/adb/lspd/cli modules disable com.mumu.fitrelief
#   logcat loading-into count = 0 (module really absent) → same "连接失败"
```

So: network fine, module irrelevant, TLS established, server refuses. Device-fingerprint spoofing was tried next and did **not** help:

```bash
RP=/data/adb/ksu/bin/resetprop
$RP -n ro.product.device corot
$RP -n ro.product.name corot
$RP -n ro.product.manufacturer Xiaomi          # Redmi's manufacturer is Xiaomi, not Redmi
$RP -n ro.hardware mt6985
$RP -n ro.board.platform mt6985
$RP -n ro.build.fingerprint "Redmi/corot/corot:15/AP3A.240905.015/1757923200:user/release-keys"
# (also tried ro.product.cpu.abilist = arm64-v8a only; reverted, no effect)
```

Still refused. Conclusion: the check lives in `libsgmain` / SecurityGuard at the native layer — it reads `/proc/self/maps`, `/proc/self/mounts` and probes for `su`. Java hooks and `resetprop` do not reach it. Doing this properly needs a Zygisk module that hides at the native level. That is exactly the gap a paid product like *Hide My Emulator* fills with its optional Proteus Zygisk companion.

**Practical warning:** flipping the fingerprint on an already-logged-in install is what kills the session. The Alipay credential is bound to the device identity; changing `ro.product.device` invalidates it and escalates risk control. If you must experiment, do it before the first login, and prefer leaving the fingerprint alone.

## 5. What the emulator cannot give you, regardless of hooks

| Missing | Consequence |
| --- | --- |
| `STEP_COUNTER` / `STEP_DETECTOR` in the HAL (`/vendor/etc/sensors/hals.conf` → `android.hardware.sensors@2.1-impl.kona.so`, a real-device dump with a hardcoded list) | any app that asks the HAL directly sees nothing; only in-process hooks can fake it |
| A GMS provider | `com.google.android.gms.permission.ACTIVITY_RECOGNITION` does not exist; the permission controller logs `NameNotFoundException` for it |
| Face-liveness capability | the campus-running mini program requires a school-mandated face check after the permission gate; that is server-side and cannot be forged client-side |

## 6. Mini programs are not WebViews

Useful negative result, because it rules out the whole `chrome://inspect` debugging approach.

```bash
adb shell cat /proc/<alipay-pid>/maps | grep -oE '/[^ ]*\.so' | grep -iE 'webview|v8|ariver'
#   libmyv8_2.12.261102132715.so
#   libnative-v8bridge.so
#   libmywebview-android-sdk.so
#   libalipaywebview_1.13.151.261124140119.so
```

The module hooks every `android.webkit.WebView` constructor and forces `setWebContentsDebuggingEnabled(true)`; the constructor is **never called** and `/proc/net/unix` contains **0** `webview_devtools` sockets. The container renders on its own V8-based engine, so there is no browser devtools to attach to and no JS to inject from outside. Page logic also is not local: unpacking all 14 `nebulaInstallApps/*.tar` bundles and searching for the dialog text yields nothing — the page is served.

## 7. End-to-end result (verified 2026-12-10)

Walked the entire flow in the main profile, with an account that had prior check-ins:

```
Alipay home → search 「四川学生阳光跑」 → service card → 运动首页
→ 去运动 → 跑步详情 → (dismiss the 「阿福」 ad popup) → 打卡 → 去打卡 → 开始
```

What happened at each gate:

| Gate | Result |
| --- | --- |
| 「申请健身运动权限」 dialog | **never appeared** |
| Pedometer SDK verdict | `FORCE-TRUE PedometerKitBridgeExtension#isSensorAvailable` → `"authState":"authed","authType":"sensor"` |
| 「人脸核身提醒」 | shown, but tapping 「去核身」 lands on `com.alipay.mobile.verifyidentity.module.password.pay.ui.PayPwdDialogActivity` — a 6-digit payment password, **not** a camera |
| Payment password | typed by the account owner; not a client-side barrier |

**Conclusion: the permission gate — the thing this project exists for — is fully solved.** Everything after it is an ordinary credential prompt the owner can satisfy.

Two traps worth knowing if you script the same path:

- **A full-screen ad sits on top of 跑步详情.** Tapping where 「打卡」 should be hits the 「阿福」 ad and navigates away to the health-promo page. You must dismiss it first (there is a 「关闭弹窗，去打卡」 button).
- **`PayPwdDialogActivity` can render as a black surface** on some emulator/GPU combinations while the widget tree is perfectly intact — `uiautomator dump` shows `请输入支付密码`, `忘记密码？` and a full 0–9 keypad with bounds:

  ```
  1 [2,1514][360,1614]   2 [362,1514][720,1614]   3 [722,1514][1080,1614]
  4 [2,1616][360,1716]   5 [362,1616][720,1716]   6 [722,1616][1080,1716]
  7 [2,1718][360,1818]   8 [362,1718][720,1818]   9 [722,1718][1080,1818]
                         0 [362,1820][720,1920]
  ```

  Drive it by those coordinates, not by screenshot. `dumpsys window` reports `secure=false` for this activity, so the black frame is a compositing artefact, not a secure-window block.

Also note the app inserts ads at several points in the flow; none of them is a gate, but any coordinate-based automation has to account for them or it will silently navigate away.

**OCR closes the loop on both problems.** `tools/ocr-find.ps1` recognises a frame with Windows.Media.Ocr and prints the exact tap coordinate together with the widget bounds:

```
$ powershell -File tools\ocr-find.ps1 -Image shots\run3.png -Find 开始
image : shots\run3.png
engine: zh-Hans-CN   lines: 13

   557   1613   开始
       bounds [497,1582][617,1642]   adb shell input tap 557 1613
```

Measured against eyeballing on the same frame: **73 px off** (estimated 1540 vs actual 1613) — precisely the difference between hitting the button and hitting the ad banner beside it. Matching ignores whitespace, so 「开 始」 and 「关闭弹窗，去打卡」 both resolve; a miss prints the closest lines and exits 1.
