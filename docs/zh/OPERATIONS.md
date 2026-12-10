# FitRelief 操作手册

约定：所有命令在 Windows PowerShell（`pwsh`）里跑；`$adb` 指 MuMu 自带 adb。

```powershell
$adb = "D:\MuMuPlayer\nx_device\15.0\shell\adb.exe"
$s   = "127.0.0.1:7555"
```

---

## 0. 前置检查

```powershell
& $adb connect $s
& $adb -s $s shell "getprop ro.build.version.release; getprop ro.product.cpu.abi"
& $adb -s $s root
Start-Sleep 5
& $adb connect $s
& $adb -s $s shell "id"            # 必须是 uid=0(root)
```

拿不到 root 就先在 MuMu 设置里打开 ROOT 权限。

---

## 1. 模拟器侧准备

四件套按顺序装好，缺一不可：

| 组件 | 检查命令 | 期望 |
|---|---|---|
| KernelSU | `& $adb -s $s shell "pm list packages | grep kernelsu"` | `me.weishu.kernelsu` |
| ZygiskNext | `& $adb -s $s shell "ls /data/adb/modules"` | 有 `zygisksu` |
| Vector | `& $adb -s $s shell "cat /data/adb/modules/zygisk_vector/module.prop"` | 有 `id=zygisk_vector` |
| LocationSpoofer | `& $adb -s $s shell "pm list packages | grep locationspoofer"` | `com.suseoaa.locationspoofer.fork` |

LocationSpoofer 要在 Vector 里对支付宝生效（它负责 GPS 轨迹，本手册不管它）。

---

## 2. 本机构建环境（只做一次）

```powershell
$base = "D:\run tool\apkbuild"
New-Item -ItemType Directory -Force -Path "$base\dl" | Out-Null

# 2.1 下载三件套
curl.exe -L --retry 3 -o "$base\dl\jdk21.zip"  "https://aka.ms/download-jdk/microsoft-jdk-21-windows-x64.zip"
curl.exe -L --retry 3 -o "$base\dl\bt34.zip"   "https://dl.google.com/android/repository/build-tools_r34-windows.zip"
curl.exe -L --retry 3 -o "$base\dl\plat35.zip" "https://dl.google.com/android/repository/platform-35_r02.zip"

# 2.2 解压（用 .NET，比 Expand-Archive 快几十倍）
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory("$base\dl\jdk21.zip",  "$base\jdk")
[System.IO.Compression.ZipFile]::ExtractToDirectory("$base\dl\bt34.zip",   "$base\bt")
[System.IO.Compression.ZipFile]::ExtractToDirectory("$base\dl\plat35.zip", "$base\plat")

# 2.3 建目录
New-Item -ItemType Directory -Force -Path `
  "$base\stub\de\robv\android\xposed\callbacks","$base\src\com\mumu\fitrelief","$base\assets","$base\build\api","$base\build\mod","$base\build\dex" | Out-Null

# 2.4 验证
& "$base\jdk\jdk-21.0.13.1+2\bin\javac.exe" -version
Get-ChildItem "$base\plat\android-35\android.jar"
Get-ChildItem "$base\bt\android-14" | Where-Object Name -match 'aapt2|d8|zipalign|apksigner'
```

路径固定成这样，后面命令可以直接抄：

```
$jdk  = "$base\jdk\jdk-21.0.13.1+2"
$ajar = "$base\plat\android-35\android.jar"
$bt   = "$base\bt\android-14"
```

---

## 3. 源码骨架（5 个存根 + 1 个主类 + 2 个资源文件）

**关键：所有文件必须无 BOM 的 UTF-8。** 用 .NET 写，不要用 `Set-Content -Encoding utf8`。

```powershell
$enc = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText("路径", $内容, $enc)
```

### 3.1 Xposed API 存根（编译期用，不进 dex）

`stub\de\robv\android\xposed\` 下五个文件：

- `IXposedHookLoadPackage.java`
```java
package de.robv.android.xposed;
import de.robv.android.xposed.callbacks.XC_LoadPackage;
public interface IXposedHookLoadPackage {
    void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable;
}
```

- `callbacks\XCallback.java`
```java
package de.robv.android.xposed.callbacks;
public abstract class XCallback {
    public static class Param {
        public Object getObjectExtra(String key) { return null; }
        public void setObjectExtra(String key, Object value) { }
    }
}
```

- `callbacks\XC_LoadPackage.java`
```java
package de.robv.android.xposed.callbacks;
import android.content.pm.ApplicationInfo;
public class XC_LoadPackage {
    public static class LoadPackageParam extends XCallback.Param {
        public String packageName;
        public String processName;
        public ClassLoader classLoader;
        public ApplicationInfo appInfo;
        public boolean isFirstApplication;
    }
}
```

- `XC_MethodHook.java`
```java
package de.robv.android.xposed;
import java.lang.reflect.Member;
import de.robv.android.xposed.callbacks.XCallback;
public abstract class XC_MethodHook extends XCallback implements Cloneable {
    protected void beforeHookedMethod(MethodHookParam param) throws Throwable { }
    protected void afterHookedMethod(MethodHookParam param) throws Throwable { }
    public static class MethodHookParam extends XCallback.Param {
        public Member method;
        public Object thisObject;
        public Object[] args;
        private Object result;
        private Throwable throwable;
        public boolean returnEarly = false;
        public Object getResult() { return result; }
        public void setResult(Object result) { this.result = result; this.returnEarly = true; }
        public Throwable getThrowable() { return throwable; }
        public void setThrowable(Throwable throwable) { this.throwable = throwable; this.returnEarly = true; }
        public Object getResultOrThrowable() throws Throwable {
            if (throwable != null) throw throwable;
            return result;
        }
    }
    public class Unhook implements IXUnhook<XC_MethodHook> {
        private final Member hookMethod;
        public Unhook(Member hookMethod) { this.hookMethod = hookMethod; }
        public XC_MethodHook getCallback() { return XC_MethodHook.this; }
        public void unhook() { }
    }
    public interface IXUnhook<T> { T getCallback(); void unhook(); }
}
```

- `XposedBridge.java`
```java
package de.robv.android.xposed;
import java.lang.reflect.Member;
import java.util.Set;
public final class XposedBridge {
    public static void log(String text) { }
    public static void log(Throwable t) { }
    public static XC_MethodHook.Unhook hookMethod(Member hookMethod, XC_MethodHook callback) { return null; }
    public static Set<XC_MethodHook.Unhook> hookAllMethods(Class<?> hookClass, String methodName, XC_MethodHook callback) { return null; }
    public static Set<XC_MethodHook.Unhook> hookAllConstructors(Class<?> hookClass, XC_MethodHook callback) { return null; }
    public static Object invokeOriginalMethod(Member method, Object thisObject, Object[] args) throws Throwable { return null; }
}
```

方法签名必须和真框架一致，否则运行时 `NoSuchMethodError`。

### 3.2 模块清单

`$base\AndroidManifest.xml`：

```xml
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.mumu.fitrelief"
    android:versionCode="1"
    android:versionName="1.0">
    <uses-sdk android:minSdkVersion="29" android:targetSdkVersion="34" />
    <application android:label="FitRelief" android:allowBackup="false" android:hasCode="true">
        <meta-data android:name="xposedmodule" android:value="true" />
        <meta-data android:name="xposeddescription" android:value="FitRelief" />
        <meta-data android:name="xposedminversion" android:value="93" />
    </application>
</manifest>
```

`$base\assets\xposed_init`（一行，无换行）：

```
com.mumu.fitrelief.Hook
```

### 3.3 主类

`$base\src\com\mumu\fitrelief\Hook.java`，实现 `IXposedHookLoadPackage`。

必须遵守三条硬规则：

1. **静态字段里不许 `new Handler(...)`**——类在 zygote fork 阶段被加载，主 Looper 还不存在，会 `ExceptionInInitializerError` 整个模块废掉。要懒加载。
2. **`Sensor.getHandle()` 之类 @hide 方法不能直接调**，用反射 + 字段兜底。
3. **类查找要 try 多个 ClassLoader**：`sAppCl`（`lpparam.classLoader`）、`ClassLoader.getSystemClassLoader()`、`Thread.currentThread().getContextClassLoader()`、`Hook.class.getClassLoader()`。

---

## 4. 编译打包签名（改一次代码走一遍）

```powershell
$base = "D:\run tool\apkbuild"; $jdk = "$base\jdk\jdk-21.0.13.1+2"
$ajar = "$base\plat\android-35\android.jar"; $bt = "$base\bt\android-14"
$env:JAVA_HOME = $jdk; $env:PATH = "$jdk\bin;$env:PATH"

# 4.1 清场
Remove-Item "$base\build\dex\*","$base\build\mod\*","$base\build\api\*",`
  "$base\build\base.apk","$base\build\unsigned.apk","$base\build\aligned.apk","$base\build\FitRelief.apk" `
  -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path "$base\build\api","$base\build\mod","$base\build\dex" | Out-Null

# 4.2 编存根（首次或改过存根才需要）
$stubs = (Get-ChildItem -Recurse "$base\stub" -Filter *.java | ForEach-Object FullName)
& "$jdk\bin\javac.exe" -encoding UTF-8 -nowarn -source 11 -target 11 -classpath $ajar -d "$base\build\api" $stubs

# 4.3 编模块
& "$jdk\bin\javac.exe" -encoding UTF-8 -nowarn -source 11 -target 11 `
    -classpath "$ajar;$base\build\api" -d "$base\build\mod" "$base\src\com\mumu\fitrelief\Hook.java"

# 4.4 dex
$cls = (Get-ChildItem -Recurse "$base\build\mod" -Filter *.class | ForEach-Object FullName)
& "$bt\d8.bat" --release --min-api 29 --lib $ajar --output "$base\build\dex" $cls

# 4.5 资源骨架
& "$bt\aapt2.exe" link -o "$base\build\base.apk" -I $ajar `
    --manifest "$base\AndroidManifest.xml" --min-sdk-version 29 --target-sdk-version 34

# 4.6 塞 dex + xposed_init
python "$base\add_dex.py"

# 4.7 对齐 + 签名
& "$bt\zipalign.exe" -f -p 4 "$base\build\unsigned.apk" "$base\build\aligned.apk"
& "$bt\apksigner.bat" sign --ks "$base\build\fitrelief.jks" --ks-key-alias fitrelief `
    --ks-pass pass:fitrelief123 --key-pass pass:fitrelief123 `
    --out "$base\build\FitRelief.apk" "$base\build\aligned.apk"
```

`add_dex.py`：

```python
import os, shutil, zipfile
base = r"D:\run tool\apkbuild"
src  = os.path.join(base, "build", "base.apk")
dst  = os.path.join(base, "build", "unsigned.apk")
shutil.copy(src, dst)
with zipfile.ZipFile(dst, "a", zipfile.ZIP_DEFLATED) as z:
    z.write(os.path.join(base, "build", "dex", "classes.dex"), "classes.dex")
    z.write(os.path.join(base, "assets", "xposed_init"), "assets/xposed_init")
print("OK", os.path.getsize(dst))
```

首次要先生成签名：

```powershell
& "$jdk\bin\keytool.exe" -genkeypair -keystore "$base\build\fitrelief.jks" -alias fitrelief `
  -keyalg RSA -keysize 2048 -validity 10000 -storepass fitrelief123 -keypass fitrelief123 `
  -dname "CN=FitRelief,OU=MuMu,O=Local,L=Local,ST=Local,C=CN" -noprompt
```

---

## 5. 安装与启用

```powershell
# 5.1 装
& $adb -s $s install -r "$base\build\FitRelief.apk"

# 5.2 重启系统（必做，见排查表第 4 条）
& $adb -s $s reboot
Start-Sleep 55
& $adb connect $s
& $adb -s $s root
Start-Sleep 10
& $adb connect $s
& $adb -s $s shell "getprop sys.boot_completed"
```

Vector 里启用（UI 操作，adb 点就好）：

```powershell
& $adb -s $s shell "monkey -p org.matrix.vector.manager -c android.intent.category.LAUNCHER 1"
Start-Sleep 6
# 模块列表里找到 FitRelief，点进去
& $adb -s $s shell "input tap 500 708"
Start-Sleep 4
# 右上角开关打开
& $adb -s $s shell "input tap 999 98"
Start-Sleep 3
# 勾选作用域「支付宝」
& $adb -s $s shell "input tap 1034 581"
Start-Sleep 3
# 点「应用」保存
& $adb -s $s shell "input tap 985 1860"
```

坐标随分辨率变，抓不准就 `uiautomator dump /sdcard/u.xml` 拉下来看 `bounds`。

```powershell
& $adb -s $s shell "uiautomator dump /sdcard/u.xml"
& $adb -s $s pull /sdcard/u.xml "D:\run tool\shots\u.xml"
```

---

## 6. 数据通道（步频由外部软件喂）

两条通道，任选或都用。

**socket（实时）**

```powershell
& $adb -s $s forward tcp:28600 tcp:28600
# 发一行就生效，回包 ok cadence=178 enabled=1
cmd /c 'echo cadence=178 enabled=1 | nc 127.0.0.1 28600'
```

**配置文件（掉电保存，1 秒轮询）**

```powershell
& $adb -s $s shell "echo 'cadence=178 enabled=1' > /data/data/com.eg.android.AlipayGphone/files/fitrelief.cfg; chmod 644 /data/data/com.eg.android.AlipayGphone/files/fitrelief.cfg"
```

格式：`cadence=30..300`、`enabled=0|1`，也吃 JSON `{"cadence":178,"enabled":true}`。

---

## 7. 验证

```powershell
# 7.1 模块是否加载
& $adb -s $s shell "logcat -d -s FitRelief | grep 'loading into'"

# 7.2 hook 是否装上
& $adb -s $s shell "logcat -d -s FitRelief | grep -E 'sensor hooks|registerListener hooked|pedometer hooked'"

# 7.3 数据通道是否通
& $adb -s $s shell "logcat -d -s FitRelief | grep 'cfg <-'"

# 7.4 关键放行点是否命中
& $adb -s $s shell "logcat -d -s FitRelief | grep -E 'FORCE-TRUE|authState'"

# 7.5 波形接管到了谁
& $adb -s $s shell "logcat -d -s FitRelief | grep 'onSensorChanged hooked'"
```

判定标准：

- 7.1 出现 `loading into com.eg.android.AlipayGphone` → 模块进了进程
- 7.3 出现 `cfg <- cadence=178 enabled=1  => cadence=178.0 enabled=true` → 外部数据通了
- 7.4 出现 `authState":"authed"` → 权限判定已放行

抓屏对照：

```powershell
& $adb -s $s shell "screencap -p /sdcard/x.png"
& $adb -s $s pull /sdcard/x.png "D:\run tool\shots\x.png"
```

---

## 8. 分身 / 多用户（MuMu 应用分身 = user 10）

MuMu 的「应用分身」是**多用户**实现的（`UserInfo{10:nemu_multi_user_10}`），给分身配模块要多做三步，少一步都不生效。

```powershell
$U = 10

# 8.1 权限（分身是独立 user，权限不共享）
& $adb -s $s shell "pm grant --user $U com.eg.android.AlipayGphone android.permission.ACTIVITY_RECOGNITION"
& $adb -s $s shell "pm grant --user $U com.eg.android.AlipayGphone android.permission.BODY_SENSORS"
& $adb -s $s shell "cmd appops set --user $U com.eg.android.AlipayGphone ACTIVITY_RECOGNITION allow"

# 8.2 作用域（用 scope add，不要用 scope set —— set 只认第一个 pkg/user）
& $adb -s $s shell "sh /data/adb/lspd/cli scope add com.mumu.fitrelief com.eg.android.AlipayGphone/$U"
& $adb -s $s shell "sh /data/adb/lspd/cli scope add com.suseoaa.locationspoofer.fork com.eg.android.AlipayGphone/$U"

# 8.3 模块本身也要装进分身，否则 ConfigCache 会丢弃 scope 行（holders 检查）
& $adb -s $s shell "pm install-existing --user $U com.mumu.fitrelief"
& $adb -s $s shell "pm install-existing --user $U com.suseoaa.locationspoofer.fork"

# 8.4 必须重启系统，holders 缓存才会重建
& $adb -s $s reboot
Start-Sleep 55; & $adb connect $s; & $adb -s $s root
```

启动分身（`am switch-user` 会失败，只能用 `--user` 拉起）：

```powershell
& $adb -s $s shell "am start-user 10"
& $adb -s $s shell "am start --user 10 -n com.eg.android.AlipayGphone/com.eg.android.AlipayGphone.AlipayLogin"
```

验证（uid 必须是 `1010xxx`，且能看到 `cfg <-`）：

```powershell
& $adb -s $s shell "ps -A -o PID,UID,ARGS | grep AlipayGphone | grep -v grep | head -5"
& $adb -s $s shell "logcat -d -s FitRelief | grep -E 'loading into|hooks installed|cfg <-' | tail -12"
```

分身的配置文件在 `/data/user/10/...`，不是 `/data/data/...`（后者永远指向 user 0）：

```powershell
& $adb -s $s shell "echo 'cadence=178 enabled=1' > /data/user/10/com.eg.android.AlipayGphone/files/fitrelief.cfg; chown u10_a54:u10_a54 /data/user/10/com.eg.android.AlipayGphone/files/fitrelief.cfg; chmod 644 /data/user/10/com.eg.android.AlipayGphone/files/fitrelief.cfg"
```

> 背景：Vector 的 `ConfigCache.kt` 有一句 `if (userId !in holders) return@forEach`，`holders` = 模块安装到的用户集合。模块只在 user 0 时，指向 user 10 的 scope 行会被静默丢弃。上游 issue：[JingMatrix/Vector #1067](https://github.com/JingMatrix/Vector/issues/1067)。

---

## 9. 故障排查

| 现象 | 原因 | 处理 |
|---|---|---|
| `javac: 非法字符: '\ufeff'` | 源码被写成 UTF-8 with BOM | 用 `[System.IO.File]::WriteAllText($p,$t,(New-Object System.Text.UTF8Encoding($false)))` 重写；已有文件读进来 `TrimStart([char]0xFEFF)` 再写回 |
| 日志 `ExceptionInInitializerError` + `Handler.<init>` NPE | 静态初始化里 `new Handler(Looper.getMainLooper())` | 改成懒加载，用到时再取 `Looper`，取不到就跳过 |
| `找不到符号: 方法 getHandle()` | `@hide` API 不在 android.jar 里 | 反射 `Sensor.class.getDeclaredMethod("getHandle")`，失败再读 `mHandle` 字段 |
| 日志 `class not found: android.content.ContextImpl` | LSPosed legacy bridge 不暴露 `XposedBridge.BOOTCLASSLOADER` | 放弃 `ContextImpl`，改 hook `android.content.ContextWrapper`（public 类，一定拿得到）兜底 |
| 模块装了但日志一条没有 | `/data/app/~~xxx==` 路径变了，lspd 缓存失效 | `adb reboot`。只 force-stop 目标应用不够 |
| `control server failed: EADDRINUSE` | 支付宝多个进程抢 28600 | 无害，主进程会占住；配置文件通道照常工作；要彻底消除就只在主进程（`processName == packageName`）开 socket |
| `zipalign: Unable to open unsigned.apk` / `apksigner: FileNotFoundException` | 前一步 `add_dex.py` 或 `d8` 失败了，`unsigned.apk` 没生成 | 回看 4.4/4.6 的退出码，`Get-ChildItem $base\build\dex` 有没有 `classes.dex` |
| `apksigner verify` 只有 v3 为 true | 正常（Android 15 支持 v3） | 无需处理 |
| 装上后 Vector 列表里看不到模块 | 缺 `xposedmodule` meta-data 或 `assets/xposed_init` 没进 APK | `unzip -l FitRelief.apk` 确认 `assets/xposed_init` + `classes.dex` 都在 |
| 小程序仍弹权限框 | 没命中 `isSensorAvailable` | `logcat -d -s FitRelief | grep FORCE-TRUE`，没输出就说明类名不对或 hook 没装上，重新扫 dex 拿类名 |

---

## 10. 扫 dex 找新目标（类名变了就用这招）

```powershell
# 扒 dex
& $adb -s $s shell "APK=`$(pm path com.eg.android.AlipayGphone | head -1 | cut -d: -f2); cd /data/local/tmp; rm -rf ali_ex; mkdir ali_ex; unzip -o `"`$APK`" -d ali_ex 'classes*.dex' 'AndroidManifest.xml' >/dev/null; ls ali_ex | wc -l"

# 按关键词找类名
& $adb -s $s shell "cd /data/local/tmp/ali_ex && cat *.dex | strings | grep -oE 'com/alipay[A-Za-z0-9/_\$]*[Pp]edometer[A-Za-z0-9/_\$]*' | sort -u"
& $adb -s $s shell "cd /data/local/tmp/ali_ex && cat *.dex | strings | grep -oE 'com/alibaba/[A-Za-z0-9/_\$]*[Pp]ermission[A-Za-z0-9/_\$]*' | sort -u"
```

拿到类名 → 丢进 `hookPedometer()` 的数组 → 重走第 4 节。
