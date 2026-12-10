package com.mumu.fitrelief;

import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Random;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * FitRelief v2.0 - MuMu emulator / Alipay mini-program fitness relief.
 *
 * v2 changes direction after studying DragonRun (github.com/iceandwatersoul0104/DragonRun)
 * and runhook (github.com/uy-li/runhook):
 *   - the winning move is NOT to invent a STEP_COUNTER sensor, it is to hook the host's own
 *     SensorEventListener implementation and rewrite SensorEvent.values in place
 *     (accelerometer -> running cadence waveform; step counter/detector -> steady increments);
 *   - the cadence/on-off is driven from OUTSIDE the process, so an external tool owns the data:
 *       socket 127.0.0.1:28600   (one line: "cadence=176 enabled=1")
 *       file   <alipay files>/fitrelief.cfg
 *
 * Also kept from v1: permission probes answered "granted", synthetic step sensors for
 * getSensorList/getDefaultSensor, and mock_location masking.
 */
public class Hook implements IXposedHookLoadPackage {

    private static final String TAG = "FitRelief";
    private static final String TARGET_PKG = "com.eg.android.AlipayGphone";

    /** per-user config path: /data/data always resolves to user 0, clones live in /data/user/<id> */
    private static String cfgPath() {
        int uid = android.os.Process.myUid();
        int userId = uid / 100000;
        return "/data/user/" + userId + "/" + TARGET_PKG + "/files/fitrelief.cfg";
    }

    private static final int TYPE_STEP_DETECTOR = Sensor.TYPE_STEP_DETECTOR;   // 18
    private static final int TYPE_STEP_COUNTER = Sensor.TYPE_STEP_COUNTER;     // 19
    private static final int FAKE_HANDLE_COUNTER = 0x5f737463;
    private static final int FAKE_HANDLE_DETECTOR = 0x5f737464;

    private static final Random RND = new Random();
    private static final Set<String> sHookedListeners = new HashSet<String>();

    private static Handler sHandler;
    private static ClassLoader sAppCl;
    private static ClassLoader sBootCl;

    private static Sensor sCounter;
    private static Sensor sDetector;
    private static SensorEventListener sCounterCb;
    private static SensorEventListener sDetectorCb;
    private static int sSteps = 4800;
    private static boolean sTicking = false;

    /* ---- externally driven state ---- */
    private static volatile float sCadence = 176f;
    private static volatile boolean sEnabled = true;
    private static volatile long sMockStart = 0L;
    private static volatile float sStepBase = -2f;

    private static final Set<String> sSeen = new HashSet<String>();

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable {
        try {
            if (lpparam == null || lpparam.packageName == null) return;
            if (!TARGET_PKG.equals(lpparam.packageName)) return;
            sAppCl = lpparam.classLoader;

            log("loading into " + lpparam.processName);
            sBootCl = bootLoader();
            hookPermissions();
            hookSensors();
            hookSensorListeners();
            hookPedometer();
            hookMockLocation();
            startControlServer();
            log("hooks installed for " + lpparam.processName + " cadence=" + sCadence + " enabled=" + sEnabled);
        } catch (Throwable t) {
            log("handleLoadPackage failed: " + t);
        }
    }

    /* ------------------------------------------------------------------ *
     * external data source: socket + file
     * ------------------------------------------------------------------ */

    private static void startControlServer() {
        new Thread(new Runnable() {
            @Override
            public void run() {
                ServerSocket ss = null;
                try {
                    ss = new ServerSocket(28600, 8, InetAddress.getByName("127.0.0.1"));
                    log("control server on 127.0.0.1:28600");
                    while (true) {
                        Socket s = ss.accept();
                        try {
                            BufferedReader r = new BufferedReader(new InputStreamReader(s.getInputStream(), "UTF-8"));
                            String line = r.readLine();
                            if (line != null) {
                                applyConfig(line);
                                log("ctl <- " + line + "  => cadence=" + sCadence + " enabled=" + sEnabled);
                            }
                            OutputStream o = s.getOutputStream();
                            o.write(("ok cadence=" + sCadence + " enabled=" + (sEnabled ? 1 : 0) + "\n").getBytes("UTF-8"));
                            o.flush();
                        } catch (Throwable ignored) {
                        } finally {
                            try { s.close(); } catch (Throwable ignored) {}
                        }
                    }
                } catch (Throwable t) {
                    log("control server failed: " + t);
                }
            }
        }, "fitrelief-ctl").start();

        new Thread(new Runnable() {
            @Override
            public void run() {
                File f = new File(cfgPath());
                long last = -1;
                while (true) {
                    try {
                        Thread.sleep(1000);
                        if (!f.exists()) continue;
                        long mod = f.lastModified();
                        if (mod == last) continue;
                        last = mod;
                        StringBuilder sb = new StringBuilder();
                        BufferedReader r = new BufferedReader(new FileReader(f));
                        String ln;
                        while ((ln = r.readLine()) != null) sb.append(ln).append(' ');
                        r.close();
                        applyConfig(sb.toString());
                        log("cfg <- " + sb + "  => cadence=" + sCadence + " enabled=" + sEnabled);
                    } catch (Throwable t) {
                        // keep quiet, retry
                    }
                }
            }
        }, "fitrelief-cfg").start();
    }

    private static void applyConfig(String line) {
        if (line == null) return;
        Matcher m = Pattern.compile("cadence[^0-9]{0,8}([0-9]{2,3})").matcher(line);
        if (m.find()) {
            float v = Float.parseFloat(m.group(1));
            if (v >= 30f && v <= 300f) sCadence = v;
        }
        Matcher e = Pattern.compile("enabled[^0-9a-zA-Z]{0,8}(1|0|true|false)", Pattern.CASE_INSENSITIVE).matcher(line);
        if (e.find()) {
            String v = e.group(1).toLowerCase();
            sEnabled = v.equals("1") || v.equals("true");
            if (!sEnabled) {
                sMockStart = 0L;
                sStepBase = -2f;
            }
        }
        if (sEnabled && sMockStart == 0L) sMockStart = SystemClock.elapsedRealtime();
    }

    /* ------------------------------------------------------------------ *
     * Track main - cadence waveform takeover (DragonRun style)
     * ------------------------------------------------------------------ */

    private static void hookSensorListeners() {
        hookRegisterOn(find("android.hardware.SensorManager"));
        hookRegisterOn(find("android.hardware.SystemSensorManager"));
    }

    private static void hookRegisterOn(Class<?> c) {
        if (c == null) return;
        try {
            XposedBridge.hookAllMethods(c, "registerListener", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam p) {
                    try {
                        if (p.args == null) return;
                        for (Object a : p.args) {
                            if (a instanceof SensorEventListener) hookListenerClass(a.getClass());
                        }
                    } catch (Throwable t) {
                        log("registerListener before error: " + t);
                    }
                }
            });
            log("registerListener hooked on " + c.getName());
        } catch (Throwable t) {
            log("hookRegisterOn " + c.getName() + " failed: " + t);
        }
    }

    private static void hookListenerClass(Class<?> cls) {
        if (cls == null) return;
        final String key = cls.getName();
        synchronized (sHookedListeners) {
            if (sHookedListeners.contains(key)) return;
            sHookedListeners.add(key);
        }
        try {
            XposedBridge.hookAllMethods(cls, "onSensorChanged", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam p) {
                    try {
                        rewrite(p);
                    } catch (Throwable t) {
                        log("rewrite error: " + t);
                    }
                }
            });
            log("onSensorChanged hooked: " + key);
        } catch (Throwable t) {
            log("hook onSensorChanged failed " + key + ": " + t);
        }
    }

    private static void rewrite(XC_MethodHook.MethodHookParam p) {
        if (!sEnabled) return;
        if (p.args == null || p.args.length == 0) return;
        Object a = p.args[0];
        if (!(a instanceof SensorEvent)) return;
        SensorEvent e = (SensorEvent) a;
        if (e.sensor == null || e.values == null) return;

        if (sMockStart == 0L) sMockStart = SystemClock.elapsedRealtime();
        long now = SystemClock.elapsedRealtime();
        double t = (now - sMockStart) / 1000.0;
        double f = sCadence / 60.0;
        double phase = 2 * Math.PI * f * t;
        int type = e.sensor.getType();

        if (type == Sensor.TYPE_ACCELEROMETER && e.values.length >= 3) {
            e.values[0] = (float) ((RND.nextDouble() - 0.5) * 0.3);
            e.values[1] = (float) (Math.cos(phase) * 1.5 + (RND.nextDouble() - 0.5) * 0.3);
            e.values[2] = (float) (9.81 + Math.sin(phase) * 3.5 + (RND.nextDouble() - 0.5) * 0.3);
            e.timestamp = SystemClock.elapsedRealtimeNanos();
        } else if (type == Sensor.TYPE_LINEAR_ACCELERATION && e.values.length >= 3) {
            e.values[0] = (float) ((RND.nextDouble() - 0.5) * 0.3);
            e.values[1] = (float) (Math.cos(phase) * 1.5);
            e.values[2] = (float) (Math.sin(phase) * 3.5);
            e.timestamp = SystemClock.elapsedRealtimeNanos();
        } else if (type == TYPE_STEP_COUNTER && e.values.length >= 1) {
            if (sStepBase < -1f) sStepBase = e.values[0];
            e.values[0] = (float) (sStepBase + t * f);
            e.timestamp = SystemClock.elapsedRealtimeNanos();
        } else if (type == TYPE_STEP_DETECTOR && e.values.length >= 1) {
            e.values[0] = 1f;
            e.timestamp = SystemClock.elapsedRealtimeNanos();
        }
    }

    /* ------------------------------------------------------------------ *
     * Alipay health / pedometer SDK - the real gate behind the "fitness permission" dialog
     * (class names harvested from the 21 dex files of com.eg.android.AlipayGphone)
     * ------------------------------------------------------------------ */

    private static final Set<String> sPedSeen = new HashSet<String>();

    private static void hookPedometer() {
        String[] classes = new String[]{
                "com.alipay.mobile.healthcommon.jsapi.PedometerBridgeExtension",
                "com.alipay.mobile.healthcommon.jsapi.PedometerKitBridgeExtension",
                "com.alipay.mobile.healthcommon.jsapi.PedometerComponentImpl",
                "com.alipay.mobile.healthcommon.jsapi.DetectUtils$DetectPedometerStatus",
                "com.alipay.mobile.healthcommon.H5Plugin.HealthPedometerBridgeExtension",
                "com.alipay.mobile.healthcommon.H5Plugin.PedometerRemoteApi",
                "com.alipay.mobile.healthcommon.PedometerServiceImpl",
                "com.alipay.mobile.healthcommon.PedometerServiceNoOp",
                "com.alipay.mobile.healthcommon.PermissionPedometerCompat",
                "com.alipay.mobile.healthcommon.permission.pedometer.PedometerPermissionGuide",
                "com.alipay.mobile.healthcommon.sdk.PedometerFactory",
                "com.alibaba.health.pedometer.core.PedometerSDK",
                "com.alibaba.health.pedometer.core.datasource.PedometerAgent",
                "com.alibaba.health.pedometer.core.datasource.PedometerManifest",
                "com.alibaba.health.pedometer.core.datasource.sensor.core.SensorPedometer",
                "com.alibaba.health.pedometer.core.datasource.feature.PedometerStatus",
                "com.alibaba.health.pedometer.core.util.PedometerUtils"
        };
        for (String cn : classes) hookPedometerClass(cn);
    }

    /** names that smell like "is it supported / authorised / available" */
    private static boolean looksLikeQuery(String n) {
        if (n == null) return false;
        String l = n.toLowerCase();
        return l.startsWith("is") || l.startsWith("has") || l.startsWith("can")
                || l.startsWith("check") || l.startsWith("support") || l.startsWith("enable")
                || l.contains("auth") || l.contains("permission") || l.contains("support")
                || l.contains("available") || l.contains("valid");
    }

    private static void hookPedometerClass(String cn) {
        try {
            Class<?> c = find(cn);
            if (c == null) return;
            if (c.isInterface()) {
                log("pedometer iface skipped: " + cn);
                return;
            }
            java.lang.reflect.Method[] ms = c.getDeclaredMethods();
            int n = 0;
            for (final java.lang.reflect.Method m : ms) {
                try {
                    XposedBridge.hookMethod(m, new XC_MethodHook() {
                        @Override
                        protected void afterHookedMethod(MethodHookParam p) {
                            try {
                                Object r = p.getResult();
                                String name = m.getName();
                                Class<?> rt = m.getReturnType();
                                tracePed(m.getDeclaringClass().getSimpleName() + "#" + name, p.args, r);
                                if (rt == boolean.class && looksLikeQuery(name) && Boolean.FALSE.equals(r)) {
                                    log("FORCE-TRUE " + m.getDeclaringClass().getSimpleName() + "#" + name);
                                    p.setResult(Boolean.TRUE);
                                }
                            } catch (Throwable ignored) {
                            }
                        }
                    });
                    n++;
                } catch (Throwable ignored) {
                }
            }
            log("pedometer hooked " + cn + " n=" + n);
        } catch (Throwable t) {
            log("hookPedometerClass " + cn + " failed: " + t);
        }
    }

    private static void tracePed(String key, Object[] args, Object result) {
        StringBuilder sb = new StringBuilder(key);
        if (args != null && args.length > 0) {
            sb.append('(');
            for (int i = 0; i < args.length && i < 4; i++) {
                if (i > 0) sb.append(',');
                Object a = args[i];
                sb.append(a == null ? "null" : (a instanceof String ? "\"" + a + "\"" : a.getClass().getSimpleName()));
            }
            sb.append(')');
        }
        sb.append(" -> ").append(result == null ? "null" : (result instanceof String ? "\"" + result + "\"" : String.valueOf(result)));
        String line = sb.toString();
        synchronized (sPedSeen) {
            if (sPedSeen.contains(line)) return;
            if (sPedSeen.size() > 300) return;
            sPedSeen.add(line);
        }
        log("PED " + line);
    }

    /* ------------------------------------------------------------------ *
     * permissions + mock location masking
     * ------------------------------------------------------------------ */

    private static void hookMockLocation() {
        try {
            Class<?> secure = find("android.provider.Settings$Secure");
            if (secure == null) return;
            XposedBridge.hookAllMethods(secure, "getString", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam p) {
                    try {
                        if (p.args == null || p.args.length < 2) return;
                        Object n = p.args[1];
                        if (n instanceof String && "mock_location".equals(n)) {
                            log("mock_location masked -> 0");
                            p.setResult("0");
                        }
                    } catch (Throwable ignored) {
                    }
                }
            });
            log("mock_location hook installed");
        } catch (Throwable t) {
            log("hookMockLocation failed: " + t);
        }
    }

    private static boolean isFit(String s) {
        if (s == null) return false;
        String u = s.toUpperCase();
        return u.contains("ACTIVITY_RECOGNITION")
                || u.contains("BODY_SENSORS")
                || u.contains("RECOGNITION")
                || u.contains("HEALTH.")
                || u.contains("STEP")
                || u.contains("PHYSICAL_ACTIVITY");
    }

    private static boolean isSelfProbeClass(String cn) {
        return cn.equals("android.content.ContextWrapper")
                || cn.equals("android.content.ContextImpl")
                || cn.equals("androidx.core.content.PermissionChecker")
                || cn.equals("androidx.core.content.ContextCompat")
                || cn.equals("android.permission.PermissionChecker");
    }

    private static void hookPermissions() {
        String[] classes = new String[]{
                "android.content.ContextImpl",
                "android.content.ContextWrapper",
                "android.app.ApplicationPackageManager",
                "android.app.AppOpsManager",
                "android.permission.PermissionChecker",
                "androidx.core.content.PermissionChecker",
                "androidx.core.content.ContextCompat"
        };
        for (String cn : classes) hookInt(cn, isSelfProbeClass(cn));

        String[] voidClasses = new String[]{
                "android.content.ContextImpl",
                "android.content.ContextWrapper"
        };
        for (String cn : voidClasses) hookVoid(cn);
    }

    private static boolean isIntApi(String m) {
        return m.equals("checkPermission")
                || m.equals("checkCallingPermission")
                || m.equals("checkCallingOrSelfPermission")
                || m.equals("checkSelfPermission")
                || m.startsWith("unsafeCheckOp")
                || m.startsWith("checkOp")
                || m.startsWith("noteOp")
                || m.startsWith("startOp");
    }

    private static boolean isVoidApi(String m) {
        return m.startsWith("enforce");
    }

    private static String[] collect(Class<?> c, boolean wantInt, boolean wantVoid) {
        List<String> out = new ArrayList<String>();
        java.lang.reflect.Method[] ms = c.getDeclaredMethods();
        for (java.lang.reflect.Method m : ms) {
            String n = m.getName();
            Class<?> r = m.getReturnType();
            if (wantInt && r == int.class && isIntApi(n)) out.add(n);
            if (wantVoid && r == void.class && isVoidApi(n)) out.add(n);
        }
        return out.toArray(new String[0]);
    }

    private static void hookInt(final String className, final boolean forceAllow) {
        try {
            Class<?> c = find(className);
            if (c == null) return;
            String[] names = collect(c, true, false);
            if (names.length == 0) {
                log("no int api on " + className);
                return;
            }
            for (final String m : names) {
                XposedBridge.hookAllMethods(c, m, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        try {
                            String probe = firstString(param.args);
                            if (isFit(probe)) {
                                log("ALLOW " + m + " :: " + probe);
                                param.setResult(Integer.valueOf(0));
                            } else if (forceAllow) {
                                param.setResult(Integer.valueOf(0));
                            }
                        } catch (Throwable t) {
                            log("hook error " + m + ": " + t);
                        }
                    }
                });
            }
            log("hooked int api " + className + " force=" + forceAllow + " n=" + names.length);
        } catch (Throwable t) {
            log("hookInt " + className + " failed: " + t);
        }
    }

    private static void hookVoid(String className) {
        try {
            Class<?> c = find(className);
            if (c == null) return;
            String[] names = collect(c, false, true);
            if (names.length == 0) return;
            for (final String m : names) {
                XposedBridge.hookAllMethods(c, m, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        try {
                            if (isFit(firstString(param.args))) param.setResult(null);
                        } catch (Throwable t) {
                            log("void hook error " + m + ": " + t);
                        }
                    }
                });
            }
            log("hooked void api " + className + " n=" + names.length);
        } catch (Throwable t) {
            log("hookVoid " + className + " failed: " + t);
        }
    }

    private static String firstString(Object[] args) {
        if (args == null) return null;
        for (Object a : args) {
            if (a instanceof String) return (String) a;
        }
        return null;
    }

    /* ------------------------------------------------------------------ *
     * synthetic step sensors (so getSensorList(19) is not empty)
     * ------------------------------------------------------------------ */

    private static void hookSensors() {
        try {
            Class<?> ssm = find("android.hardware.SystemSensorManager");
            if (ssm == null) return;

            XposedBridge.hookAllMethods(ssm, "getDefaultSensor", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    int type = asInt(param.args, 0);
                    Sensor s = fake(type);
                    if (s != null) {
                        log("getDefaultSensor(" + type + ") -> virtual");
                        param.setResult(s);
                    }
                }
            });

            XposedBridge.hookAllMethods(ssm, "getSensorList", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    int type = asInt(param.args, 0);
                    Sensor s = fake(type);
                    if (s != null) {
                        List<Sensor> one = new ArrayList<Sensor>(1);
                        one.add(s);
                        log("getSensorList(" + type + ") -> virtual");
                        param.setResult(one);
                    }
                }

                @SuppressWarnings("unchecked")
                @Override
                protected void afterHookedMethod(MethodHookParam param) {
                    int type = asInt(param.args, 0);
                    if (type != -1) return;
                    Object r = param.getResult();
                    if (!(r instanceof List)) return;
                    List<Sensor> merged = new ArrayList<Sensor>((List<Sensor>) r);
                    addIfMissing(merged, counter());
                    addIfMissing(merged, detector());
                    param.setResult(merged);
                }
            });

            XposedBridge.hookAllMethods(ssm, "getFullSensorList", new XC_MethodHook() {
                @SuppressWarnings("unchecked")
                @Override
                protected void afterHookedMethod(MethodHookParam param) {
                    Object r = param.getResult();
                    if (!(r instanceof List)) return;
                    List<Sensor> merged = new ArrayList<Sensor>((List<Sensor>) r);
                    addIfMissing(merged, counter());
                    addIfMissing(merged, detector());
                    param.setResult(merged);
                }
            });

            // only intercept our own synthetic sensors; real ones must keep flowing
            XposedBridge.hookAllMethods(ssm, "registerListenerImpl", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    try {
                        if (param.args == null || param.args.length < 2) return;
                        Object l = param.args[0];
                        Object s = param.args[1];
                        if (!(l instanceof SensorEventListener) || !(s instanceof Sensor)) return;
                        int h = sensorHandle((Sensor) s);
                        if (h != FAKE_HANDLE_COUNTER && h != FAKE_HANDLE_DETECTOR) return;
                        if (h == FAKE_HANDLE_COUNTER) sCounterCb = (SensorEventListener) l;
                        else sDetectorCb = (SensorEventListener) l;
                        log("registerListener(fake handle " + Integer.toHexString(h) + ") captured");
                        startTicker();
                        param.setResult(Boolean.TRUE);
                    } catch (Throwable t) {
                        log("registerListenerImpl hook error: " + t);
                    }
                }
            });

            log("sensor hooks installed");
        } catch (Throwable t) {
            log("hookSensors failed: " + t);
        }
    }

    /** Sensor.getHandle() is @hide - go through reflection, fall back to the field. */
    private static int sensorHandle(Sensor s) {
        if (s == null) return -9;
        try {
            java.lang.reflect.Method m = Sensor.class.getDeclaredMethod("getHandle");
            m.setAccessible(true);
            Object v = m.invoke(s);
            if (v instanceof Integer) return ((Integer) v).intValue();
        } catch (Throwable ignored) {
        }
        try {
            Field f = findField(Sensor.class, "mHandle");
            if (f != null) {
                f.setAccessible(true);
                Object v = f.get(s);
                if (v instanceof Integer) return ((Integer) v).intValue();
            }
        } catch (Throwable ignored) {
        }
        return -9;
    }

    private static int asInt(Object[] args, int idx) {        if (args == null || args.length <= idx) return -1;
        Object o = args[idx];
        return (o instanceof Integer) ? ((Integer) o).intValue() : -1;
    }

    private static void addIfMissing(List<Sensor> list, Sensor s) {
        if (s == null) return;
        for (Sensor x : list) {
            if (x != null && x.getType() == s.getType()) return;
        }
        list.add(s);
    }

    private static Sensor fake(int type) {
        if (type == TYPE_STEP_COUNTER) return counter();
        if (type == TYPE_STEP_DETECTOR) return detector();
        return null;
    }

    private static synchronized Sensor counter() {
        if (sCounter == null) sCounter = build(TYPE_STEP_COUNTER);
        return sCounter;
    }

    private static synchronized Sensor detector() {
        if (sDetector == null) sDetector = build(TYPE_STEP_DETECTOR);
        return sDetector;
    }

    private static Sensor build(int type) {
        try {
            Constructor<Sensor> c = Sensor.class.getDeclaredConstructor();
            c.setAccessible(true);
            Sensor s = c.newInstance();
            boolean counter = (type == TYPE_STEP_COUNTER);

            put(s, "mName", counter ? "Step Counter (virtual)" : "Step Detector (virtual)");
            put(s, "mVendor", "MuMuVirtual");
            put(s, "mVersion", Integer.valueOf(1));
            put(s, "mHandle", Integer.valueOf(counter ? FAKE_HANDLE_COUNTER : FAKE_HANDLE_DETECTOR));
            put(s, "mType", Integer.valueOf(type));
            put(s, "mMaxRange", Integer.valueOf(1000000));
            put(s, "mResolution", Float.valueOf(1.0f));
            put(s, "mPower", Float.valueOf(0.15f));
            put(s, "mMinDelay", Integer.valueOf(0));
            put(s, "mMaxDelay", Integer.valueOf(0));
            put(s, "mFlags", Integer.valueOf(0));
            put(s, "mStringType", counter ? "android.sensor.step_counter" : "android.sensor.step_detector");
            put(s, "mRequiredPermission", null);
            put(s, "mRequiredHalVersion", Integer.valueOf(0));

            log("built virtual sensor type=" + type);
            return s;
        } catch (Throwable t) {
            log("build(" + type + ") failed: " + t);
            return null;
        }
    }

    private static void put(Object obj, String name, Object value) {
        try {
            Field f = findField(obj.getClass(), name);
            if (f == null) return;
            f.setAccessible(true);
            f.set(obj, value);
        } catch (Throwable t) {
            log("put " + name + " failed: " + t);
        }
    }

    private static Field findField(Class<?> c, String name) {
        while (c != null) {
            try {
                return c.getDeclaredField(name);
            } catch (Throwable ignored) {
                c = c.getSuperclass();
            }
        }
        return null;
    }

    private static synchronized void startTicker() {
        if (sTicking) return;
        final Handler h = handler();
        if (h == null) return;
        sTicking = true;
        h.postDelayed(TICK, 500);
        log("fake-sensor ticker started");
    }

    private static synchronized Handler handler() {
        if (sHandler != null) return sHandler;
        try {
            Looper l = Looper.getMainLooper();
            if (l == null) l = Looper.myLooper();
            if (l == null) return null;
            sHandler = new Handler(l);
        } catch (Throwable t) {
            return null;
        }
        return sHandler;
    }

    private static final Runnable TICK = new Runnable() {
        @Override
        public void run() {
            try {
                if (!sTicking) return;
                int step = sEnabled ? 2 : 0;
                sSteps += step;
                if (sCounterCb != null) emit(sCounterCb, counter(), new float[]{(float) sSteps});
                if (sDetectorCb != null && step > 0) emit(sDetectorCb, detector(), new float[]{1.0f});
            } catch (Throwable t) {
                log("tick error: " + t);
            } finally {
                if (sTicking) {
                    Handler h = handler();
                    if (h != null) h.postDelayed(this, 500);
                }
            }
        }
    };

    private static void emit(SensorEventListener l, Sensor s, float[] values) {
        try {
            if (s == null) return;
            SensorEvent e = newEvent(s, values);
            if (e != null) l.onSensorChanged(e);
        } catch (Throwable t) {
            log("emit error: " + t);
        }
    }

    private static SensorEvent newEvent(Sensor s, float[] values) {
        try {
            Constructor<SensorEvent> c = SensorEvent.class.getDeclaredConstructor(int.class);
            c.setAccessible(true);
            SensorEvent e = c.newInstance(Integer.valueOf(16));
            put(e, "sensor", s);
            Field vf = findField(SensorEvent.class, "values");
            if (vf != null) {
                vf.setAccessible(true);
                Object v = vf.get(e);
                if (v instanceof float[]) {
                    float[] dst = (float[]) v;
                    int n = Math.min(dst.length, values.length);
                    for (int i = 0; i < n; i++) dst[i] = values[i];
                }
            }
            put(e, "accuracy", Integer.valueOf(0));
            put(e, "timestamp", Long.valueOf(SystemClock.elapsedRealtimeNanos()));
            return e;
        } catch (Throwable t) {
            log("newEvent failed: " + t);
            return null;
        }
    }

    /* ------------------------------------------------------------------ *
     * class lookup
     * ------------------------------------------------------------------ */

    private static ClassLoader bootLoader() {
        try {
            Class<?> xb = Class.forName("de.robv.android.xposed.XposedBridge", false, Hook.class.getClassLoader());
            Field f = xb.getDeclaredField("BOOTCLASSLOADER");
            f.setAccessible(true);
            Object v = f.get(null);
            if (v instanceof ClassLoader) return (ClassLoader) v;
        } catch (Throwable ignored) {
        }
        return null;
    }

    private static Class<?> find(String name) {
        ClassLoader[] ls = new ClassLoader[]{
                sBootCl,
                sAppCl,
                ClassLoader.getSystemClassLoader(),
                Thread.currentThread().getContextClassLoader(),
                Hook.class.getClassLoader()
        };
        for (ClassLoader cl : ls) {
            if (cl == null) continue;
            try {
                return Class.forName(name, false, cl);
            } catch (Throwable ignored) {
            }
        }
        try {
            return Class.forName(name);
        } catch (Throwable ignored) {
        }
        log("class not found: " + name);
        return null;
    }

    private static void log(String msg) {
        XposedBridge.log(TAG + ": " + msg);
        android.util.Log.i(TAG, msg);
    }
}
