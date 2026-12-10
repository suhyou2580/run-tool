# Deployment

End-to-end, from an empty emulator to a module that is actually injecting. Each
step ends with a check that tells you whether to continue.

Assumes [docs/REQUIREMENTS.md](REQUIREMENTS.md) has been read — that page lists
what to install; this page is the order to do it in.

---

## 0. See where you stand

```powershell
powershell -ExecutionPolicy Bypass -File tools\preflight.ps1
```

Expected at this point: `git`/`python` PASS, everything device-side FAIL. That is
the map of what remains. Re-run it after every step below; the section numbers
here match the script's sections.

---

## 1. Download and install the emulator, then root it

**This is step zero — nothing below works without an emulator.**

1. **Download MuMu Player 12** from <https://mumu.163.com/> and install it.
   LDPlayer 9 and BlueStacks 5 are known to work as well; MuMu is what this was
   verified on (Android 15 / SDK 35 / x86_64).
2. **Before the first boot**, open the emulator settings → ROOT permission and
   turn it on. (Turning it on later also works, but needs a reboot.)
3. Boot the emulator, then:

```powershell
$adb = "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe"
& $adb connect 127.0.0.1:7555
& $adb devices -l
& $adb root
Start-Sleep 5
& $adb connect 127.0.0.1:7555
& $adb shell id
```

**Check:** `uid=0(root)`. If it still says `uid=2000(shell)`, the emulator's ROOT
switch is off — reboot the emulator after enabling it.

> After every reboot adbd falls back to the shell uid. Re-run `adb root` before
> any command that writes `/data/adb`.

## 2. KernelSU (or Magisk)

Install the manager APK, run it, let it set up root.

```powershell
& $adb shell pm list packages | Select-String kernelsu
& $adb shell "ls /data/adb/modules"
```

**Check:** the package is present and `/data/adb/modules` lists directories.
(It may be empty at this point — that is fine.)

## 3. Zygisk Next

Flash the Zygisk Next zip through the root manager (or `adb push` + install via
the manager UI), then reboot.

```powershell
& $adb shell "ls /data/adb/modules"
```

**Check:** `zygisksu` is listed. Without it, Vector will install but never load.

## 4. Vector (the hook framework)

Install the Vector zip as a root module, reboot, then open the manager once so it
initialises its config.

```powershell
& $adb shell "sh /data/adb/lspd/cli status"
```

**Check:**

```
Framework Version: 2.2
API Version: 102
Enabled Modules: N
```

If `cli` is missing, Vector did not install properly — re-flash it.

## 5. Build and install the module

```powershell
powershell -ExecutionPolicy Bypass -File tools\build.ps1
```

First run downloads ~300 MB of toolchain into `apkbuild\` and prints the three
resolved paths. It ends with `[ok] …\FitRelief.apk (N KB)`.

```powershell
& $adb install -r apkbuild\build\FitRelief.apk
```

**Check:** `Success`. Then **reboot** — a freshly installed or updated module is
not picked up until the system is restarted (the `/data/app/~~xxx==` path changes
and the daemon's cache goes stale).

```powershell
& $adb reboot
Start-Sleep 60
& $adb connect 127.0.0.1:7555
& $adb root
```

## 6. Enable it and set the scope

In the framework manager (Vector / LSPosed Manager):

1. **Modules** → find `FitRelief` → toggle it on
2. Open it → **Scope** → tick the target app (`com.eg.android.AlipayGphone`)
3. **Apply**

Or drive it from the CLI:

```powershell
& $adb shell "sh /data/adb/lspd/cli modules enable com.mumu.fitrelief"
& $adb shell "sh /data/adb/lspd/cli scope add com.mumu.fitrelief com.eg.android.AlipayGphone/0"
```

**Check:**

```powershell
& $adb shell "sh /data/adb/lspd/cli scope ls com.mumu.fitrelief"
```

shows the target with user id `0`.

## 7. Permission watchdog

Keeps `ACTIVITY_RECOGNITION` granted across revokes and new installs.

```powershell
& $adb push scripts\90-mumu-fitness-grant.sh /data/adb/service.d/
& $adb shell "chmod 755 /data/adb/service.d/90-mumu-fitness-grant.sh"
& $adb shell "setsid sh /data/adb/service.d/90-mumu-fitness-grant.sh >/dev/null 2>&1 < /dev/null &"
Start-Sleep 45
& $adb shell "cat /data/local/tmp/mumu_fitness_grant.log"
```

**Check:** the log ends with `boot sweep done; packages=N targets=M`.

It runs again automatically on every boot (that is what `service.d` is for).

## 8. Preflight again

```powershell
powershell -ExecutionPolicy Bypass -File tools\preflight.ps1
```

**Check:** `RESULT: PASS (0 failures, 0 warnings)` — or at worst a warning about
the watchdog if you skipped step 7.

## 9. Prove it end to end

Start the target app and open the mini program that was complaining.

```powershell
& $adb shell "am start -n com.eg.android.AlipayGphone/com.eg.android.AlipayGphone.AlipayLogin"
& $adb shell "logcat -d -s FitRelief | Select-String 'loading into|FORCE-TRUE|authState'"
```

| What you should see | Meaning |
| --- | --- |
| `loading into com.eg.android.AlipayGphone` | module reached the process |
| `hooked int api android.content.ContextWrapper force=true n=5` | permission hooks installed |
| `pedometer hooked … n=22` | SDK hooks installed |
| `FORCE-TRUE PedometerKitBridgeExtension#isSensorAvailable` | the actual gate was hit |
| `"authState":"authed"` | **the gate is answered — the dialog should be gone** |

If the dialog is still there, the class names have probably changed in a newer
Alipay build. Re-harvest them:

```bash
adb shell "APK=\$(pm path com.eg.android.AlipayGphone | cut -d: -f2); \
  mkdir -p /data/local/tmp/ali_ex && cd /data/local/tmp/ali_ex && \
  unzip -o \"\$APK\" 'classes*.dex' >/dev/null"
adb shell "cd /data/local/tmp/ali_ex && cat *.dex | strings \
  | grep -oE 'com/alipay[A-Za-z0-9/_\$]*[Pp]edometer[A-Za-z0-9/_\$]*' | sort -u"
```

then add the new names to the class list in `Hook.hookPedometer()` and rebuild.

## 10. Driving the UI without guessing coordinates

The mini program is not a WebView and its container exposes no per-widget bounds
to `uiautomator`, so every automated tap has to come from somewhere. Eyeballing a
screenshot is off by **30–70 device pixels** — measured on the 「去打卡」 page,
where the 开始 button sits at `(557,1613)` while a visual estimate gave
`(551,1540)`, which lands on the ad banner beside it.

`tools/ocr-find.ps1` closes that gap using the OCR engine that ships with Windows:

```powershell
# screenshot the device, then locate a button
powershell -ExecutionPolicy Bypass -File tools\ocr-find.ps1 -Pull -Find "开始"

#   557   1613   开始
#        bounds [497,1582][617,1642]   adb shell input tap 557 1613

# no -Find lists everything the screen says - the fastest way to find out
# which page you are actually on after a stray tap
powershell -ExecutionPolicy Bypass -File tools\ocr-find.ps1 -Pull -All
```

Matching ignores whitespace (so 「开 始」 matches `开始`) and is
case-insensitive. Exit code is 1 when nothing matches, and the closest lines are
printed so you can correct the keyword:

```
no match for '人脸核身'
closest lines:
     132    231  阳光跑
     557   1613  开始
```

Requirements: the 中文(简体) OCR language pack — Settings → Time & Language →
Language → 中文(简体) → Options → Optical character recognition. Run it under
`powershell.exe` (5.1); PowerShell 7 cannot call WinRT without the
`Microsoft.Windows.SDK.NET` projection assembly, and the script says so instead
of failing obscurely.

Two practical notes:

- **The screenshot may be black while the UI is fine.** On some emulator/GPU
  combinations `PayPwdDialogActivity` composites as an empty surface, yet OCR on
  a normal frame still works and `uiautomator dump` still shows the full tree.
  Do not conclude the app is broken from a black `screencap`.
- **Ads move the layout.** The flow inserts full-screen promos (「阿福」) over
  跑步详情; a hardcoded tap meant for 打卡 hits the ad and navigates away. Locate
  by text each time instead of caching coordinates.

---

## 11. Optional: cloned profiles

An emulator "app clone" is a second Android user. Extra steps are required, and
skipping one silently disables the module inside the clone. Full procedure and
the reason: [MULTIUSER.md](MULTIUSER.md). Short version:

```powershell
$U = 10
& $adb shell "pm grant --user $U com.eg.android.AlipayGphone android.permission.ACTIVITY_RECOGNITION"
& $adb shell "sh /data/adb/lspd/cli scope add com.mumu.fitrelief com.eg.android.AlipayGphone/$U"
& $adb shell "pm install-existing --user $U com.mumu.fitrelief"   # otherwise the scope row is dropped
& $adb reboot
```

## 12. Rolling back

```powershell
# stop and remove the watchdog
& $adb shell "pkill -f 90-mumu-fitness; rm -f /data/adb/service.d/90-mumu-fitness-grant.sh"

# disarm the module
& $adb shell "sh /data/adb/lspd/cli modules disable com.mumu.fitrelief"

# uninstall everything the module touched
& $adb uninstall com.mumu.fitrelief
& $adb shell "pm uninstall --user 10 com.mumu.fitrelief"   # per clone, if used
```

Revoking the permission itself is safe at any time:

```powershell
& $adb shell "pm revoke com.eg.android.AlipayGphone android.permission.ACTIVITY_RECOGNITION"
```

Note that revoking a dangerous permission kills the app process — Android does
that on purpose.

---

## Troubleshooting order

When something is off, always work top-down — the failures cascade:

1. `preflight.ps1` sections 1–3 — is the plumbing even there?
2. section 5 — is the module enabled **and** scoped?
3. section 6 — did it log `loading into` after the last reboot?
4. section 9 — did the specific gate hook fire?

The most common causes, in order of frequency:

| Symptom | Cause | Fix |
| --- | --- | --- |
| No `loading into` at all | module installed but not enabled, or the device was not rebooted after install | enable + `adb reboot` |
| `loading into` for some processes only | scope lists the package but a clone profile is involved | see [MULTIUSER.md](MULTIUSER.md) |
| Hooks installed, dialog persists | Alipay renamed the pedometer classes | re-harvest class names (step 9) |
| `HANDLER` NPE in the framework log | module touched `Looper` in a static initialiser | lazy-init, see [BUILDING.md](BUILDING.md) |
| `ContextImpl` not found | expected — LSPosed does not expose `BOOTCLASSLOADER` | hook `ContextWrapper` instead |
