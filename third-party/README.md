# LocationSpoofer 1.35.1

The only third-party tree in this repository. It is the build running on the
reference device.

| | |
| --- | --- |
| Version | **1.35.1** (versionCode 50) |
| Application id | **`com.suseoaa.locationspoofer.fork`** |
| Structure | single module (`app/`), 63 Kotlin files, 20 180 lines |
| Hook layer | one 278 KB `LocationHooker.kt` |
| Built APK ABI | `arm64-v8a` only |
| Licence | **GPL-3.0** — see `LICENSE` in this directory |

| Document | Covers |
| --- | --- |
| [SOURCE.md](locationspoofer-1.35/SOURCE.md) | provenance, why it exists here, what was excluded, what is inside |
| [BUILD-NOTES.md](locationspoofer-1.35/BUILD-NOTES.md) | Windows build resources, root grant, map keys, architecture, deployment, symptom table |

Codes are not in this repository.

---

## The three things that cost the most time

### 1. A black map is usually your key, not the code

AMap keys bind to **both** the application id and the **signing certificate SHA1**.
A key registered for a different package, or against a release certificate when you
built `assembleDebug`, produces a black `TextureMapView` with no error dialog.

- register at <https://console.amap.com/dev/key/app>
- paste `com.suseoaa.locationspoofer.fork` and the SHA1 of the keystore you sign with
- `INVALID_USER_SCODE` in the log means the SHA1 does not match

### 2. Root is granted per app, and withholding it fails silently

```
KernelSU / APatch / Magisk  →  find com.suseoaa.locationspoofer.fork  →  grant, permanent
```

Without the grant the UI works, the map may render, and **nothing is spoofed**. No
error appears.

### 3. It runs fine on x86_64 — verified on screen

This app works on the same x86_64 MuMu instance as everything else. Verified by
launching it and looking at it: the AMap panel renders normally (streets, place
names, rivers, the 「高德地图」 logo), coordinates display, buttons respond.

The map is drawn by **WebView**, not by the AMap native SDK. Measured on the running
process:

```
# the app process has Chromium's webview, not the map SDK
grep -oE '/[^ ]*\.so' /proc/<pid>/maps | grep -i webview
  libwebviewchromium_loader.so
  libwebviewchromium_plat_support.so

# and no map native library anywhere in the system
for p in /proc/[0-9]*; do grep -qsE 'amap|baidu' $p/maps && echo $pid; done
  (no output)
```

So the 19.5 MB `libAMapSDK_MAP_v10_0_600.so` inside the APK is **never loaded** — the
map tiles come from the WebView path. That is why an `arm64-v8a`-only APK renders
fine on an x86_64 host: the code that would need arm64 never runs.

### What *does* fail: a rebuilt APK

The installed build has `extractNativeLibs=false` and `primaryCpuAbi=arm64-v8a`, so
its libraries are mapped straight out of the APK. A **rebuild** can differ — AGP
version, `useLegacyPackaging`, or a different signing/install path change how the
native libraries are packaged, and then the map SDK *does* get loaded and *does*
fail:

| Rebuild symptom | Meaning |
| --- | --- |
| `dlopen "...libBaiduMapSDK_base_v8_2_0.so" is for EM_AARCH64 (183) instead of EM_X86_64 (62)` | the library was actually loaded this time, and the host could not satisfy it |
| `No implementation found for ... JNITools.initClass(...)` | library loaded after extracting, but JNI registration failed |

That is a property of *that* build, not of the app. **The build that is installed
works**; if you rebuild and hit those messages, the packaging changed and the native
path is now being taken.

> **Correction.** Earlier revisions of this page claimed the map panel was black on
> x86_64 and that "the spoofing works while the map does not". Both were wrong — I
> had inferred black-screen from `/proc/<pid>/maps` failing to show the map library,
> without ever looking at the screen. The lack of the library is real; the conclusion
> drawn from it was not.

---

## Build

Gradle's wrapper jar is included (48 KB, Apache-2.0), so no bootstrap step is needed.

```powershell
cd third-party\locationspoofer-1.35
$env:ANDROID_HOME = "C:\path\to\Android\Sdk"
.\gradlew.bat assembleRelease
```

Requirements: **JDK 17+**, Android SDK **platform 35**, build-tools 34+.
Gradle 8.13 is pinned in the wrapper (Tencent mirror; swap `distributionUrl` if
unreachable).

Signing needs a `keystore.properties` at the repository root — that file is not
included. Release builds fail without it.

Use `assembleRelease`, not `assembleDebug`, for the SHA1 reason in §1.

Full detail: [BUILD-NOTES.md](locationspoofer-1.35/BUILD-NOTES.md).

---

## Symptom table

| Symptom | Cause | Where |
| --- | --- | --- |
| black map, no error | no AMap key entered | §1 |
| black map, key entered | key registered for another package / SHA1 | §1 |
| black map, key correct | debug build, debug SHA1 not registered | §1 |
| `INVALID_USER_SCODE` | key's SHA1 ≠ signing certificate | §1 |
| **black map but spoofing works** | **expected on x86_64** | §3 |
| UI fine, nothing spoofed | root not granted to this app | §2 |
| `INSTALL_FAILED_NO_MATCHING_ABIS` | x86_64 host without arm64 translation | §3 |
| release build fails at signing | no `keystore.properties` | Build |
| `dlopen ... EM_AARCH64 (183) instead of EM_X86_64 (62)` | trying to load an arm64 map lib on x86_64 | §3 |
