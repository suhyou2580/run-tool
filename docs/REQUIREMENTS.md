# Requirements

Nothing in this repository is a binary. This page is the shopping list: what to
install, where to get it, which version this project was verified against, and
how to confirm each piece is working.

Three groups:

- **A. Emulator side** — what runs the target app. You install these by hand.
- **B. Host tools** — what runs the build scripts. You install these by hand.
- **C. Fetched automatically** — `tools/build.ps1` downloads these into
  `apkbuild/` on first run; do not download them yourself.

---

## A. Emulator side

### A1. An Android emulator — **install this first**

> **Step zero.** Nothing else in this repository can run without it. Download,
> install, boot, and enable root before touching anything else.

| | |
| --- | --- |
| Verified with | **MuMu Player 12** (Android 15 / SDK 35, x86_64) |
| Also known to work | LDPlayer 9, BlueStacks 5, Android Studio AVD — anything where you can enable root and install an LSPosed framework |
| Download | <https://mumu.163.com/> (official site) |
| Why | the target app only exists as an Android app; the whole project is about what an emulator *does not* provide |

```text
1. Download MuMu Player 12 from https://mumu.163.com/
2. Install it, then open 设置 / Settings -> ROOT permission and turn it on
3. Boot the emulator
4. adb connect 127.0.0.1:7555 && adb devices -l
```

Verify: `adb devices` lists a device, and

```bash
adb shell getprop ro.build.version.sdk     # 35 on the verified setup
adb shell getprop ro.product.cpu.abi       # x86_64
```

### Only if an arm64 app crash-loops: Hyper-V breaks translation

**The Android 15 image described above is the verified default and it works.** This
section is a troubleshooting note for one specific failure — it is **not** a reason
to run Android 12 instead, and it is not the common case. If your apps launch
normally, skip it.

Symptoms appear as a crash loop with a JNI symbol failure in an arm64-only app. Seen
against Alipay itself:

```
UnsatisfiedLinkError: No implementation found for void
  com.alipay.multiplatform.common.antdlog.Logger.native_logger_set_escape_biz(long, boolean)
    at com.alipay.mobile.common.logging.LogCatLog.<clinit>
```

with, in the same session:

```
TranslateGameManager: onAppLaunch: packageName = com.eg.android.AlipayGphone,
                      supportTranslateReally = false
/proc/<pid>/maps            → libnb.so present, libantdlog_cpp.so absent
logcat | native_bridge2_initialize → no output for the Alipay process
```

while another arm64 app on the same instance logs
`libnb : enter native_bridge2_initialize ... arm64` and works normally. The app
crash-loops; nothing in this repository is involved.

If you hit that symptom:

1. **Turn Hyper-V off** (or use a MuMu instance created with `hyperv_enabled=false`)
   and re-check — this is the first thing to rule out, and usually enough.
2. **Last resort:** create a MuMu **Android 12** instance and install the whole stack
   there. The A12 image ships extra translation components that the A15 image omits
   (`libhp12_x86*.so`, a complete `abi-select` list). This is a workaround for a
   specific host configuration, **not an upgrade path** — the A15 image is what this
   project was verified on, and it works everywhere the translation layer cooperates.
3. If neither works, try LDPlayer 9 / BlueStacks 5.

Check the state before blaming anything else:

```bash
adb shell getprop ro.dalvik.vm.native.bridge     # libnb.so = translation configured
adb shell getprop ro.dalvik.vm.isa.arm64         # x86_64 = arm64 via translation
adb shell "logcat -d | grep -i native_bridge2_initialize | tail -3"
```

If that last command prints nothing for your target app while it prints for others,
the translation layer is declining that app — an emulator problem, not a module
problem.

> MuMu ships its own adb at `D:\MuMuPlayer\nx_device\15.0\shell\adb.exe` (the
> exact version directory varies). You do **not** need a separate platform-tools
> install, but you do need to know the path — `tools/preflight.ps1` probes the
> known locations automatically.
>
> **Custom install path?** MuMu can be relocated (e.g. `D:\123\应用\MuMuPlayer`), and
> the probe list only covers the defaults. Pass it explicitly:
>
> ```powershell
> powershell -File tools\preflight.ps1 -Adb "D:\your\path\MuMuPlayer\nx_device\15.0\shell\adb.exe"
> ```

### A2. Root

| | |
| --- | --- |
| Verified with | **KernelSU 3.2.5** |
| Alternative | Magisk (any recent version); `resetprop` ships with Magisk, in KernelSU it lives at `/data/adb/ksu/bin/resetprop` |
| Download | <https://github.com/tiann/KernelSU/releases> · <https://github.com/topjohnwu/Magisk/releases> |
| Why | the module needs `/data/adb/service.d` for the boot watchdog, and `su` for the permission commands |

Enable it inside the emulator first (MuMu: Settings → ROOT permission), then
install the manager APK and let it patch/set up root.

Verify:

```bash
adb root
adb shell id        # uid=0(root)
adb shell ls /data/adb/modules
```

### A3. Zygisk implementation

| | |
| --- | --- |
| Verified with | **Zygisk Next** |
| Download | <https://github.com/Dr-TSNG/ZygiskNext/releases> |
| Why | Vector is a Zygisk module; without a Zygisk implementation it never loads |

Install as a root module (flash the zip through your root manager), then reboot.

Verify: `/data/adb/modules/zygisksu` exists and, after a reboot,
`adb shell ls /data/adb/modules` still lists it.

### A4. Hook framework

| | |
| --- | --- |
| Verified with | **Vector 2.2 (3120-7afa2b83-JingMatrix-Vector), API 102** |
| Alternative | any LSPosed-compatible framework with API 93+ |
| Download | <https://github.com/JingMatrix/Vector/releases> (or <https://github.com/JingMatrix/LSPosed/releases>) |
| Why | the module is an Xposed module; the framework performs the injection |

Install the module zip as a root module, reboot, then open the manager app.

Verify:

```bash
adb shell sh /data/adb/lspd/cli status
#   Framework Version: 2.2
#   API Version: 102
#   Enabled Modules: N
```

### A5. Optional: a location spoofer

| | |
| --- | --- |
| Verified with | **LocationSpoofer 1.35.1** (`com.suseoaa.locationspoofer.fork`) |
| Source in this repo | [`third-party/locationspoofer-1.35/`](../third-party/locationspoofer-1.35/SOURCE.md) |
| Why | only needed if the workout must follow a specific route. The fitness-permission fix does not depend on it. |

**Two things differ from the rest of this page:**

1. **Root must be granted to the app itself**, per app, in the root manager
   (KernelSU / APatch / Magisk). Without that grant the UI works, the map renders,
   and **nothing is spoofed — with no error shown**.
2. **It needs its own AMap key**, registered against the package name *and* the
   signing certificate SHA1. A key belonging to another build answers
   `INVALID_USER_SCODE` and the map stays black.

It **runs on the x86_64 emulator described in A1 without any special handling** —
verified by launching it and looking at the screen, map included. Its APK is
`arm64-v8a`-only, but the map is drawn by **WebView** rather than the AMap native
SDK, so the architecture never comes into play. Full detail:
[third-party/README.md](../third-party/README.md).

---

## B. Host tools

### B1. Git

| | |
| --- | --- |
| Any 2.x | needed only to clone the repo; the GitHub "Download ZIP" button works too |
| Download | <https://git-scm.com/download/win> |

Verify: `git --version`

### B2. Python 3

| | |
| --- | --- |
| Verified with | Python 3.12 |
| Minimum | 3.6 (uses f-string-free code and `argparse` only) |
| Download | <https://www.python.org/downloads/windows/> or `winget install Python.Python.3.12` |
| Why | `tools/add_dex.py` packs the dex into the APK |

**Windows gotcha:** the `python3` command on Windows is frequently a *Microsoft
Store stub* that opens the store instead of running Python. `tools/build.ps1`
resolves `python`, then `python3`, then `py -3`, and prints which one it used.
If you get "no Python 3 found", that is why.

Verify:

```powershell
python --version    # or: py -3 --version
```

### B3. PowerShell

| | |
| --- | --- |
| Windows PowerShell 5.1 (built in) or PowerShell 7+ | runs `tools/build.ps1` and `tools/preflight.ps1` |

macOS / Linux users can read `docs/BUILDING.md` and run the same tools by hand —
every command is spelled out there.

### B4. adb

| | |
| --- | --- |
| Comes with the emulator; a separate platform-tools install also works |
| Download (optional) | <https://developer.android.com/tools/releases/platform-tools> |

`tools/preflight.ps1` probes, in order: `-Adb` argument, `%ADB%`, `adb` on PATH,
then the known MuMu and SDK locations. It never scans a drive.

---

## C. Fetched automatically by `tools/build.ps1`

Do not download these yourself; the script verifies and caches them under
`apkbuild/` (git-ignored):

| Component | URL | Purpose |
| --- | --- | --- |
| OpenJDK 21 (zip) | `https://aka.ms/download-jdk/microsoft-jdk-21-windows-x64.zip` | `javac`, `keytool` |
| Android build-tools r34 | `https://dl.google.com/android/repository/build-tools_r34-windows.zip` | `aapt2`, `d8`, `zipalign`, `apksigner` |
| Android platform 35 | `https://dl.google.com/android/repository/platform-35_r02.zip` | `android.jar` for `javac` |

Total download roughly 300 MB. Re-running the build reuses the archives.

---

## One-command check

```powershell
powershell -ExecutionPolicy Bypass -File tools\preflight.ps1
```

It checks every item above in order — host tools, adb, device, root, Zygisk,
Vector, users, module installation, scope, live injection, permission state,
watchdog — and exits non-zero if anything is missing. Output looks like:

```
1. build host
  [PASS] git: git version 2.45.1.windows.1
  [PASS] python: Python 3.12.4
2. adb and device
  [PASS] adb: D:\MuMuPlayer\nx_device\15.0\shell\adb.exe
  [PASS] device online: 127.0.0.1:7555
  [PASS] adb shell is root
...
RESULT: PASS (0 failures, 0 warnings)
```
