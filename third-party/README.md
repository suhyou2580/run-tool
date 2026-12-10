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

### 3. On x86_64 the map is black but the spoofing works

| Capability | Needs native `.so`? | x86_64 MuMu |
| --- | --- | --- |
| **Location injection** — Xposed hook on `system_server`'s `GnssLocationProvider` | **no** | **works** |
| Map rendering — AMap / Baidu `TextureMapView` | **yes** | **black** |

Measured on the running process: the map libraries are never mapped
(`/proc/<pid>/maps` has no `amap`/`baidu`), while injection runs continuously
(`logcat` shows `[PUSH] Native(GCJ-02 ...)` targeting
`com.android.server.location.gnss.GnssLocationProvider`, with `native=1`).

MuMu's `libnb` translates a whitelist of **games**
(`TranslateGameManager: supportTranslateReally=false` for this app), so arm64 map
libraries never load. Adding `x86_64` to `splits` does not help — the SDK AARs ship
no such slice.

**Enter coordinates as text instead of clicking the map and the spoofer is fully
functional on x86_64.**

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
