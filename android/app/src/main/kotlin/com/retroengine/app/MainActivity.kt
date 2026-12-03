package com.retroengine.app

import android.app.AppOpsManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.util.Base64
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.retroengine.app/permission"
        private const val LAUNCHER_CHANNEL = "com.retroengine.app/launcher"
        // 单调时钟：SystemClock.elapsedRealtime() + 开机周期标识。
        private const val TIME_CHANNEL = "com.retroengine.app/time"
        // 使用情况访问权限与前台应用查询。
        private const val USAGE_CHANNEL = "com.retroengine.app/usage"
        private const val SYNC_CHANNEL_ID = "save_sync"
        private const val SYNC_NOTIFICATION_ID = 1001
        private const val RETROARCH_ACTIVITY =
            "com.retroarch.browser.retroactivity.RetroActivityFuture"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        allowDrawingIntoCutout()
        // 必须放在 super.onCreate 之后：FlutterActivity 会在 onCreate 末尾调用
        // configureStatusBarForFullscreenFlutterExperience，把系统栏重新显示出来。
        hideSystemBars()
    }

    override fun onResume() {
        super.onResume()
        hideSystemBars()
    }

    /**
     * 窗口重新获得焦点时再隐藏一次系统栏。
     *
     * 从模拟器、系统设置页、权限弹窗返回后，Android 会把状态栏和导航栏还原；
     * 而 targetSdk 36 起 Flutter 在 Android 上强制 edgeToEdge、Dart 侧的
     * SystemChrome 已无法隐藏系统栏（引擎会忽略），只能在这里兜底。
     */
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    /** 允许内容画到刘海 / 挖孔区域，否则状态栏隐藏后屏幕顶部仍会空出一条。 */
    private fun allowDrawingIntoCutout() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        window.attributes = window.attributes.also {
            it.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
    }

    /**
     * 沉浸式全屏：隐藏状态栏（时间、电量）和导航栏，内容铺满整屏；
     * 从屏幕边缘滑动可临时唤出系统栏，松手后自动收回。
     *
     * Android 11 起 [View.setSystemUiVisibility] 已废弃，Android 15 起边到边
     * 强制执行后旧标志位更不可靠，所以 API 30+ 走 [WindowInsetsController]，
     * 只有 24~29 才退回旧标志位。
     */
    @Suppress("DEPRECATION")
    private fun hideSystemBars() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.apply {
                hide(WindowInsets.Type.systemBars())
                systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            window.decorView.systemUiVisibility = (
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openAllFilesAccessSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                                intent.data = Uri.parse("package:$packageName")
                                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                            } else {
                                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                intent.data = Uri.parse("package:$packageName")
                                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "hasAllFilesAccess" -> {
                        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Environment.isExternalStorageManager()
                        } else {
                            // API 30 以下不存在 MANAGE_EXTERNAL_STORAGE，交由 Dart 侧
                            // 处理传统的 READ/WRITE_EXTERNAL_STORAGE 权限，避免误报"已有权限"。
                            false
                        }
                        result.success(granted)
                    }
                    // 供 Dart 侧判断是否需要申请传统存储权限（API 30+ 已不适用）。
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    // 自动同步的前置条件：当前是否连接 Wi-Fi。
                    "isWifi" -> result.success(isWifiConnected())
                    // 同步结果通知（通知栏展示上一次同步的摘要）。
                    "notify" -> {
                        val title = call.argument<String>("title") ?: "存档同步"
                        val body = call.argument<String>("body") ?: ""
                        result.success(postSyncNotification(title, body))
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LAUNCHER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listApps" -> {
                        try {
                            // Dart 侧只给「预置模拟器包名」请求图标，避免把上百个
                            // 应用的图标全部编码进通道拖慢首次加载。
                            val icons = (call.argument<List<*>>("icons"))
                                ?.filterIsInstance<String>()
                                ?.toSet()
                                ?: emptySet()
                            // 主页「已安装应用」分类需要全部图标；直接落盘返回路径，
                            // 避免上百张图以 Base64 走通道。
                            val allIcons = call.argument<Boolean>("allIcons") ?: false
                            result.success(listLaunchableApps(icons, allIcons))
                        } catch (e: Exception) {
                            result.error("list_failed", e.message, null)
                        }
                    }
                    // 单个应用的安装信息（图标 + 版本），用于模拟器管理页刷新。
                    "packageInfo" -> {
                        val pkg = call.argument<String>("package")?.trim().orEmpty()
                        if (pkg.isEmpty()) {
                            result.error("bad_args", "缺少包名", null)
                        } else {
                            result.success(packageInfo(pkg, withIcon = true))
                        }
                    }
                    // 设备信息：用于多设备同步列表里的设备名与平台标识。
                    "deviceInfo" -> result.success(deviceInfo())
                    "launch" -> {
                        try {
                            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                            result.success(launchApp(args))
                        } catch (e: Exception) {
                            result.error("launch_failed", e.message ?: e.javaClass.simpleName, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TIME_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // elapsedRealtime 包含深度休眠时间，且不受用户改时间 /
                    // NTP 校时 / 时区切换影响，是游玩计时最可靠的时钟源。
                    "sample" -> result.success(
                        mapOf(
                            "elapsed_ms" to SystemClock.elapsedRealtime(),
                            "boot_id" to bootId()
                        )
                    )
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, USAGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAccess" -> result.success(hasUsageAccess())
                    "openSettings" -> result.success(openUsageAccessSettings())
                    "foregroundPackage" -> {
                        val windowMs = call.argument<Number>("windowMs")?.toLong() ?: 40_000L
                        result.success(foregroundPackage(windowMs))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** 开机周期标识：重启后变化，用于判断旧的 elapsed 记录是否仍然有效。 */
    private fun bootId(): String? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT).toString()
            } else {
                null
            }
        } catch (e: Exception) {
            null
        }
    }

    /** 是否已获得「使用情况访问」权限（特殊权限，只能由用户在系统设置里授予）。 */
    private fun hasUsageAccess(): Boolean {
        return try {
            val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    Process.myUid(),
                    packageName
                )
            } else {
                @Suppress("DEPRECATION")
                appOps.checkOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    Process.myUid(),
                    packageName
                )
            }
            mode == AppOpsManager.MODE_ALLOWED
        } catch (e: Exception) {
            false
        }
    }

    private fun openUsageAccessSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    /**
     * 查询窗口内最后一次进入前台的包名。
     *
     * 只能用 UsageStatsManager：Android 5.1+ 的 getRunningAppProcesses 已经
     * 只返回本应用自己的进程。返回 null 表示未授权 / 窗口内无事件。
     */
    private fun foregroundPackage(windowMs: Long): String? {
        return try {
            val usm = getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager
                ?: return null
            val end = System.currentTimeMillis()
            val events = usm.queryEvents(end - windowMs, end) ?: return null
            var pkg: String? = null
            val event = UsageEvents.Event()
            while (events.hasNextEvent()) {
                events.getNextEvent(event)
                // MOVE_TO_FOREGROUND 与 API 29 的 ACTIVITY_RESUMED 取值相同。
                @Suppress("DEPRECATION")
                if (event.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND) {
                    pkg = event.packageName
                }
            }
            pkg
        } catch (e: Exception) {
            null
        }
    }

    /** 当前网络是否通过 Wi-Fi 连接（旧系统退化为 NetworkInfo 判断）。 */
    private fun isWifiConnected(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val caps = cm.getNetworkCapabilities(cm.activeNetwork)
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
            } else {
                @Suppress("DEPRECATION")
                cm.activeNetworkInfo?.type == ConnectivityManager.TYPE_WIFI
            }
        } catch (e: Exception) {
            // 无法判断时按「满足条件」处理，避免自动同步被静默禁用。
            true
        }
    }

    /**
     * 在通知栏展示一次同步结果。
     *
     * 通知渠道固定复用，重复同步只更新同一条通知（ID 固定为 1001），
     * 不会在通知栏堆积历史记录。
     */
    private fun postSyncNotification(title: String, body: String): Boolean {
        return try {
            val manager = NotificationManagerCompat.from(this)
            if (!manager.areNotificationsEnabled()) return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    SYNC_CHANNEL_ID,
                    "存档同步",
                    NotificationManager.IMPORTANCE_DEFAULT
                )
                channel.description = "云存档同步与快照结果"
                manager.createNotificationChannel(channel)
            }
            val icon = applicationInfo.icon
            val notification = NotificationCompat.Builder(this, SYNC_CHANNEL_ID)
                .setSmallIcon(icon)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setOnlyAlertOnce(true)
                .build()
            manager.notify(SYNC_NOTIFICATION_ID, notification)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun listLaunchableApps(
        iconPackages: Set<String>,
        allIcons: Boolean = false
    ): List<Map<String, String?>> {
        val pm = packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        @Suppress("DEPRECATION")
        val resolved = pm.queryIntentActivities(intent, 0)
        val apps = LinkedHashMap<String, Map<String, String?>>()
        for (info in resolved) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (pkg == packageName) continue
            if (apps.containsKey(pkg)) continue
            val label = try {
                info.loadLabel(pm).toString()
            } catch (e: Exception) {
                pkg
            }
            val version = packageVersion(pkg)
            val drawable = if (allIcons || iconPackages.contains(pkg)) {
                try {
                    info.loadIcon(pm)
                } catch (e: Exception) {
                    null
                }
            } else {
                null
            }
            val icon = if (!allIcons) iconBase64(drawable) else null
            val iconPath = if (allIcons) iconFile(pkg, drawable) else null
            apps[pkg] = mapOf(
                "package" to pkg,
                "label" to label,
                "version" to version,
                "icon" to icon,
                "iconPath" to iconPath
            )
        }
        return apps.values.toList()
    }

    /** 单个应用的安装信息；未安装时 `installed=false`。 */
    private fun packageInfo(pkg: String, withIcon: Boolean): Map<String, Any?> {
        val pm = packageManager
        return try {
            val info = pm.getApplicationInfo(pkg, 0)
            val label = try {
                pm.getApplicationLabel(info).toString()
            } catch (e: Exception) {
                pkg
            }
            mapOf(
                "package" to pkg,
                "installed" to true,
                "label" to label,
                "version" to packageVersion(pkg),
                "icon" to if (withIcon) iconBase64(pm.getApplicationIcon(info)) else null
            )
        } catch (e: Exception) {
            mapOf("package" to pkg, "installed" to false)
        }
    }

    /** 设备信息：厂商/型号/SDK 版本，供多设备列表显示与区分。 */
    private fun deviceInfo(): Map<String, Any?> = mapOf(
        "manufacturer" to Build.MANUFACTURER.orEmpty(),
        "brand" to Build.BRAND.orEmpty(),
        "model" to Build.MODEL.orEmpty(),
        "device" to Build.DEVICE.orEmpty(),
        "sdkInt" to Build.VERSION.SDK_INT,
        "release" to Build.VERSION.RELEASE.orEmpty()
    )

    private fun packageVersion(pkg: String): String {
        return try {
            @Suppress("DEPRECATION")
            val info = packageManager.getPackageInfo(pkg, 0)
            info.versionName.orEmpty()
        } catch (e: Exception) {
            ""
        }
    }

    /**
     * 把应用图标编码成 96px 的 PNG Base64。
     *
     * 用绘制而非直接取 BitmapDrawable 的位图，兼容自适应图标与矢量图；
     * 尺寸压到 96px 是为了让上百个图标的传输量保持在几百 KB 以内。
     */
    private fun iconBase64(drawable: Drawable?, size: Int = 96): String? {
        if (drawable == null) return null
        return try {
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            bitmap.recycle()
            Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        } catch (e: Exception) {
            null
        } catch (e: OutOfMemoryError) {
            null
        }
    }

    /**
     * 把应用图标画成 PNG 存进缓存目录，返回绝对路径。
     *
     * 同名文件已存在时直接复用：图标不会每次进主页都重新编码。
     */
    private fun iconFile(pkg: String, drawable: Drawable?, size: Int = 144): String? {
        if (drawable == null) return null
        return try {
            val dir = File(cacheDir, "app_icons").apply { mkdirs() }
            val safeName = pkg.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val file = File(dir, "$safeName.png")
            if (file.exists() && file.length() > 0L) return file.absolutePath
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            file.outputStream().use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }
            bitmap.recycle()
            file.absolutePath
        } catch (e: Exception) {
            null
        } catch (e: OutOfMemoryError) {
            null
        }
    }

    /**
     * 启动游戏，返回 `{direct: bool}`：
     * - true：ROM 已交给模拟器，正常情况下会直接进入游戏；
     * - false：目标应用不支持直接加载，只打开了主界面。
     *
     * 启动方式按 [mode]（Dart 侧传来的小写标识）分派。旧配置里可能还留着
     * ACTION_VIEW，这里对 AetherSX2 系应用自动改用专用启动方式。
     */
    private fun launchApp(args: Map<*, *>): Map<String, Any?> {
        val pkg = (args["package"] as? String)?.trim()
            ?: return launchResult(
                success = false,
                reason = "missing_package",
                message = "缺少目标应用包名"
            )
        val mode = (args["mode"] as? String ?: "app").lowercase(Locale.ROOT)
        val activity = (args["activity"] as? String)?.trim().orEmpty()
        val filePath = (args["filePath"] as? String)?.trim()
        val mime = (args["mime"] as? String)?.takeIf { it.isNotBlank() } ?: "*/*"
        val core = (args["core"] as? String)?.trim().orEmpty()
        val cores = (args["cores"] as? List<*>)?.filterIsInstance<String>().orEmpty()
        val extras = (args["extras"] as? Map<*, *>)
            ?.entries
            ?.mapNotNull { entry ->
                val key = entry.key?.toString()?.trim().orEmpty()
                val value = entry.value?.toString()
                if (key.isEmpty() || value == null) null else key to value
            }
            ?.toMap()
            .orEmpty()
        val pm = packageManager

        val launchIntent = try {
            pm.getLaunchIntentForPackage(pkg)
        } catch (e: Exception) {
            null
        } ?: return launchResult(
            success = false,
            reason = "not_installed",
            message = "「$pkg」未安装或没有启动入口",
            packageName = pkg,
            mode = mode
        )

        fun openMainScreen(reason: String, message: String): Map<String, Any?> {
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return try {
                startActivity(launchIntent)
                launchResult(
                    success = true,
                    direct = false,
                    reason = reason,
                    message = message,
                    packageName = pkg,
                    mode = mode,
                    activity = launchIntent.component?.className
                )
            } catch (e: Exception) {
                launchResult(
                    success = false,
                    reason = "start_failed",
                    message = "无法打开「$pkg」：${e.message ?: e.javaClass.simpleName}",
                    packageName = pkg,
                    mode = mode
                )
            }
        }

        val rom = if (mode != "app" && !filePath.isNullOrBlank()) File(filePath) else null
        if (rom == null) {
            return openMainScreen("app_only", "该配置只打开模拟器主界面，没有传入游戏")
        }
        if (!rom.exists()) {
            return launchResult(
                success = false,
                reason = "rom_missing",
                message = "游戏文件不存在：${rom.absolutePath}",
                packageName = pkg,
                mode = mode
            )
        }

        // 依次尝试可用的启动方式；显式组件或 intent-filter 不匹配时跳过，
        // 而不是把“打不开游戏”当成成功。
        val builders = ArrayList<() -> LaunchAttempt>()
        when (mode) {
            "retroarch" -> builders.add { buildRetroArchIntent(pkg, activity, rom, core, cores, extras) }
            "aethersx2" -> builders.add { buildAetherSx2Intent(pkg, activity, rom, extras) }
            else -> {
                if (isAetherSx2Package(pkg)) {
                    builders.add { buildAetherSx2Intent(pkg, activity, rom, extras) }
                }
                builders.add {
                    LaunchAttempt(
                        Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri(rom), mime)
                            setPackage(pkg)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            extras.forEach { (k, v) -> putExtra(k, v) }
                        },
                        direct = true
                    )
                }
            }
        }

        for (build in builders) {
            val attempt = try {
                build()
            } catch (e: Exception) {
                continue
            }
            val intent = attempt.intent
            if (pm.resolveActivity(intent, 0) == null) continue
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                startActivity(intent)
                return launchResult(
                    success = true,
                    direct = attempt.direct,
                    reason = if (attempt.direct) "ok" else "core_unresolved",
                    message = attempt.message ?: "",
                    packageName = pkg,
                    mode = mode,
                    activity = intent.component?.className,
                    corePath = attempt.corePath,
                    configPath = attempt.configPath
                )
            } catch (e: Exception) {
                // 目标应用拒绝该 intent（未导出/权限不足等），继续尝试下一种。
            }
        }
        return openMainScreen("fallback", "目标模拟器不接受直接加载游戏，已打开其主界面")
    }

    /** 统一结果结构，Dart 侧据此展示成功/失败原因与诊断信息。 */
    private fun launchResult(
        success: Boolean,
        reason: String,
        message: String,
        direct: Boolean = false,
        packageName: String? = null,
        mode: String? = null,
        activity: String? = null,
        corePath: String? = null,
        configPath: String? = null
    ): Map<String, Any?> = mapOf(
        "success" to success,
        "direct" to direct,
        "reason" to reason,
        "message" to message,
        "package" to packageName,
        "mode" to mode,
        "activity" to activity,
        "corePath" to corePath,
        "configPath" to configPath
    )

    /**
     * 一种启动尝试：[direct] 表示该方式是否真的把 ROM 交给了模拟器。
     * [message] 为空表示无额外说明。
     */
    private class LaunchAttempt(
        val intent: Intent,
        val direct: Boolean,
        val message: String? = null,
        val corePath: String? = null,
        val configPath: String? = null
    )

    private fun isAetherSx2Package(pkg: String): Boolean =
        pkg == "xyz.aethersx2.android" || pkg == "org.pcsx2.pcsx2"

    /**
     * AetherSX2 / PCSX2 Android：EmulationActivity 通过 `bootPath` 字符串 extra
     * 接收 ROM。参照 Pegasus 等成熟前端验证过的命令，这里必须传**纯文件系统
     * 绝对路径**（如 /storage/emulated/0/ROM/PS2/game.iso），既不能加 file://
     * 前缀，也不能用 content:// 文档 URI——模拟器只会把 extra 原样当作路径打开，
     * 带上 URI 前缀时无法还原成真实路径，表现为黑屏或停在 BIOS 引导界面。
     * 配合 CLEAR_TASK/CLEAR_TOP/NO_HISTORY 重建任务栈。
     */
    private fun buildAetherSx2Intent(
        pkg: String,
        activity: String,
        rom: File,
        extras: Map<String, String>
    ): LaunchAttempt {
        val targetActivity = activity.ifEmpty {
            findEmulationActivity(pkg) ?: "$pkg.EmulationActivity"
        }
        val intent = Intent(Intent.ACTION_MAIN).apply {
            component = ComponentName(pkg, targetActivity)
            // 直接传绝对路径字符串，不要包成 Uri。
            putExtra("bootPath", rom.absolutePath)
            extras.forEach { (k, v) -> putExtra(k, v) }
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            addFlags(Intent.FLAG_ACTIVITY_NO_HISTORY)
        }
        return LaunchAttempt(intent, direct = true)
    }

    /** 在该应用内查找名为 *EmulationActivity 的 Activity（不同分支类名略有差异）。 */
    private fun findEmulationActivity(pkg: String): String? {
        return try {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(pkg, PackageManager.GET_ACTIVITIES)
                .activities
                ?.mapNotNull { it.name }
                ?.firstOrNull { it.substringAfterLast('.').endsWith("EmulationActivity") }
        } catch (e: Exception) {
            null
        }
    }

    /**
     * RetroArch：RetroActivityFuture 通过 ROM / LIBRETRO / CONFIGFILE 三个
     * extra 接收内容。自 2025 年夜行版起，外部启动必须在 LIBRETRO 里给出核心
     * 的**完整绝对路径**（见 libretro/RetroArch#17433），只传核心文件名会出现
     * “path is not set” 致命错误并黑屏退回主菜单。
     */
    private fun buildRetroArchIntent(
        pkg: String,
        activity: String,
        rom: File,
        core: String,
        cores: List<String>,
        extras: Map<String, String>
    ): LaunchAttempt {
        val dataDir = File(packageManager.getApplicationInfo(pkg, 0).dataDir)
        val corePath = resolveRetroArchCore(pkg, dataDir, core, cores)
        // CONFIGFILE 必须无条件传：RetroArch 靠它确定配置目录，缺省时会提示
        // Config directory not set，读不到用户配置（核心、存档、按键映射全部
        // 退回默认值）。每个 RetroArch 变体各自的配置文件互相独立。
        val configPath = resolveRetroArchConfig(pkg)

        val intent = Intent(Intent.ACTION_MAIN).apply {
            component = ComponentName(pkg, activity.ifEmpty { RETROARCH_ACTIVITY })
            putExtra("ROM", rom.absolutePath)
            corePath?.let { putExtra("LIBRETRO", it) }
            putExtra("CONFIGFILE", configPath)
            // 用户自定义参数放在最后，允许覆盖 CONFIGFILE 等默认值。
            extras.forEach { (k, v) -> putExtra(k, v) }
            // 注意：不要加 QUITFOCUS。它会让 RetroArch 在加载内容后立即退出当前
            // 会话，全新启动时表现为黑屏；成熟前端均不使用该 extra。
        }
        // 只要能给出核心完整路径就算“已把 ROM 交给模拟器”。
        return LaunchAttempt(
            intent,
            direct = corePath != null,
            message = if (corePath == null) {
                "未能定位libretro核心，RetroArch 可能停在主界面"
            } else {
                null
            },
            corePath = corePath,
            configPath = configPath
        )
    }

    /**
     * 解析 RetroArch 配置文件 retroarch.cfg 的绝对路径。
     *
     * 不能再用“文件存在才传”的写法：Android 11+ 的分区存储下，本应用即使持有
     * MANAGE_EXTERNAL_STORAGE 也无法可靠探测其它应用 Android/data/<pkg>
     * 里的文件（[File.isFile] 常常恒为 false），于是 CONFIGFILE 被丢弃，
     * RetroArch 因为没有配置目录而提示 Config directory not set。
     *
     * 解析顺序：
     * 1. RetroArch 默认位置 Android/data/<pkg>/files/retroarch.cfg；
     * 2. 用户把配置目录改到共享存储时的 RetroArch/retroarch.cfg；
     * 3. 都探测不到时仍返回默认位置，由 RetroArch 自行创建，避免缺参数。
     */
    private fun resolveRetroArchConfig(pkg: String): String {
        val storageRoot = Environment.getExternalStorageDirectory().absolutePath
        val defaultPath = File(storageRoot, "Android/data/$pkg/files/retroarch.cfg").absolutePath
        if (File(defaultPath).isFile) return defaultPath
        // 默认位置探测不到有两种可能：配置还没生成（首次启动，RetroArch 会在
        // 该路径自行创建），或分区存储让我们看不到其它应用的 Android/data。
        // 后者的情况下再看用户是否把配置放到了共享存储的 RetroArch 目录，
        // 该目录本应用可以真实读取，探测结果可信。
        val shared = File(storageRoot, "RetroArch/retroarch.cfg")
        if (shared.isFile) return shared.absolutePath
        return defaultPath
    }

    /**
     * 按「配置的核心 -> 平台推荐核心」顺序解析出核心的完整绝对路径。
     *
     * 关键：Android 11+ 的分区存储让本应用无法用 [File.isFile] 探测 RetroArch
     * 私有目录 /data/user/0/<pkg>/cores 下的文件（探测恒为 false），但 RetroArch
     * 自己能正常读取该目录。因此对内部 dataDir 直接拼出规范路径返回，不做存在性
     * 检查；只有外部共享存储上的核心目录才真正校验文件是否存在。
     */
    private fun resolveRetroArchCore(
        pkg: String,
        dataDir: File,
        core: String,
        cores: List<String>
    ): String? {
        val externalRoot =
            "${Environment.getExternalStorageDirectory().absolutePath}/Android/data/$pkg"
        // 外部共享存储上的核心目录，本应用持有 MANAGE_EXTERNAL_STORAGE，可真实校验。
        val externalCoreDirs = listOf(
            File(externalRoot, "cores"),
            File(externalFilesRoot(pkg), "cores")
        )
        // RetroArch 私有核心目录的规范位置（运行时由 RetroArch 自身读取）。
        val internalCoreDir = File(dataDir, "cores")

        for (raw in (listOf(core) + cores).map { it.trim() }.filter { it.isNotEmpty() }) {
            // 已经是绝对路径：能访问就校验，访问不到的私有路径直接信任返回。
            if (raw.startsWith("/")) {
                val f = File(raw)
                if (f.isFile || !f.canRead()) return raw
                continue
            }
            // 同时兼容完整文件名（mgba_libretro_android.so）和裸核心名（mgba），
            // 后者按 RetroArch Android 的命名规则补成 <name>_libretro_android.so。
            val names = linkedSetOf(raw)
            if (!raw.endsWith(".so")) {
                names.add("${raw}_libretro_android.so")
            }
            for (name in names) {
                // 优先返回外部共享存储上确实存在的核心。
                for (dir in externalCoreDirs) {
                    val file = File(dir, name)
                    if (file.isFile) return file.absolutePath
                }
                // 回退到内部私有目录的规范完整路径，交给 RetroArch 自行加载。
                return File(internalCoreDir, name).absolutePath
            }
        }
        return null
    }

    /** 目标应用的外部私有目录：/storage/emulated/0/Android/data/<pkg>/files */
    private fun externalFilesRoot(pkg: String): String =
        "${Environment.getExternalStorageDirectory().absolutePath}/Android/data/$pkg/files"

    private fun contentUri(file: File): Uri {
        return try {
            FileProvider.getUriForFile(
                applicationContext,
                "$packageName.fileprovider",
                file
            )
        } catch (e: IllegalArgumentException) {
            throw IllegalStateException("无法把游戏文件共享给模拟器：${e.message}")
        }
    }
}