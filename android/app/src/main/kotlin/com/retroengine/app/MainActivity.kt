package com.retroengine.app

import android.app.AppOpsManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.ClipData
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
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.StrictMode
import android.os.SystemClock
import android.provider.Settings
import android.util.Base64
import android.util.Log
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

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

        /** 已安装应用列表的缓存有效期：图标编码很贵，短时间内重复查询直接复用。 */
        private const val APPS_CACHE_TTL_MS = 60_000L
    }

    /** 双屏异显桥接（副屏 Activity + 第二个 Flutter 引擎）。 */
    private var dualScreenBridge: DualScreenBridge? = null

    /** 手柄「轴」形式的方向输入桥接（十字键被报成 hat / 摇杆轴时）。 */
    private var gamepadAxisBridge: GamepadAxisBridge? = null

    /** 应用列表查询放到后台线程，避免解码上百个图标时阻塞输入分发（ANR）。 */
    private val appsExecutor = Executors.newSingleThreadExecutor()
    private val uiHandler = Handler(Looper.getMainLooper())
    private var appsCache: List<Map<String, String?>>? = null
    private var appsCacheAt = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        allowDrawingIntoCutout()
        // 必须放在 super.onCreate 之后：FlutterActivity 会在 onCreate 末尾调用
        // configureStatusBarForFullscreenFlutterExperience，把系统栏重新显示出来。
        hideSystemBars()
        suppressSystemFocusHighlight()
    }

    override fun onResume() {
        super.onResume()
        hideSystemBars()
        // 副屏 Activity 可能已被系统回收（例如内存紧张时），
        // 回到前台时补展示一次，否则用户会以为双屏功能失效了。
        dualScreenBridge?.onHostResume()
        // 副屏窗口拉起时会拿走系统输入焦点，手柄按键随之被投递到副屏，
        // 主屏就完全收不到按键（见 restoreInputFocus）。回到前台后立刻抢回来。
        restoreInputFocus()
    }

    override fun onPause() {
        // 主屏离开前台后副屏会被系统单独回收，桥接据此区分「后台回收」与
        // 「用户主动关闭」，避免无意义的自动重试。
        dualScreenBridge?.onHostPause()
        super.onPause()
    }

    override fun onDestroy() {
        gamepadAxisBridge?.dispose()
        gamepadAxisBridge = null
        dualScreenBridge?.dispose()
        dualScreenBridge = null
        // 后台图标线程随 Activity 一起收摊，避免进程存活期间留着空转线程。
        runCatching { appsExecutor.shutdownNow() }
        super.onDestroy()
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
        if (hasFocus) {
            hideSystemBars()
            suppressSystemFocusHighlight()
            restoreInputFocus()
        }
    }

    /**
     * 手柄按键统一走「先窗口默认分发，再显式投给 FlutterView」两条路。
     *
     * 冷启动 / 从后台回来时，窗口里可能没有任何视图持有焦点（副屏 Activity
     * 拿走了焦点，或焦点还没落到 [FlutterView] 上）。此时
     * [android.view.Window.dispatchKeyEvent] 找不到投递目标，直接返回 false，
     * 按键就被系统丢掉了——方向键尤其明显，因为没被消费的 DPAD 还会触发
     * Android 自己的焦点搜索，看起来就是「只有上下左右失灵，摸一下屏幕才好」。
     *
     * 所以默认分发失败时再补一次直投：能到 [FlutterView] 的按键一律照常进引擎，
     * 返回键 / 音量键等系统键不在此列，保持原来的系统行为。
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        // 有手柄把同一次操作同时报成「按键 + 轴」：按键先到的，记下时间让轴
        // 那条路让开；轴先到的，这条按键就只是影子，直接吞掉。否则一次按键
        // 会移动两格（网格、选项、设置里都是「按一下跳过两个栏目」）。
        if (event.action == KeyEvent.ACTION_DOWN) {
            if (gamepadAxisBridge?.noteKeyEvent(event.keyCode) == true) return true
        }
        if (super.dispatchKeyEvent(event)) return true
        if (!isGamepadKey(event.keyCode)) return false
        return deliverKeyToMain(event)
    }

    /**
     * 手柄把十字键报成轴（`AXIS_HAT_X` / `AXIS_HAT_Y`，或混在左摇杆上）时，
     * 事件只会出现在这里，永远不会变成 KeyEvent —— 这正是「A / B / X / Y 都能用，
     * 方向键却一点反应都没有」的根因。读轴、判方向、做边沿检测后交给 Flutter。
     */
    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        gamepadAxisBridge?.handleMotionEvent(event)
        // 抖动手臂 / 摇杆回弹之类的读数照旧交给系统，不阻断原有链路。
        return super.dispatchGenericMotionEvent(event)
    }

    /** 属于手柄 / 方向键的按键码：这些键必须保证能进 Flutter。 */
    private fun isGamepadKey(keyCode: Int): Boolean = when (keyCode) {
        KeyEvent.KEYCODE_DPAD_UP,
        KeyEvent.KEYCODE_DPAD_DOWN,
        KeyEvent.KEYCODE_DPAD_LEFT,
        KeyEvent.KEYCODE_DPAD_RIGHT,
        KeyEvent.KEYCODE_DPAD_CENTER,
        KeyEvent.KEYCODE_ENTER,
        KeyEvent.KEYCODE_ESCAPE,
        KeyEvent.KEYCODE_BUTTON_A,
        KeyEvent.KEYCODE_BUTTON_B,
        KeyEvent.KEYCODE_BUTTON_X,
        KeyEvent.KEYCODE_BUTTON_Y,
        KeyEvent.KEYCODE_BUTTON_L1,
        KeyEvent.KEYCODE_BUTTON_R1,
        KeyEvent.KEYCODE_BUTTON_L2,
        KeyEvent.KEYCODE_BUTTON_R2,
        KeyEvent.KEYCODE_BUTTON_START,
        KeyEvent.KEYCODE_BUTTON_SELECT,
        KeyEvent.KEYCODE_BUTTON_MODE,
        KeyEvent.KEYCODE_BUTTON_THUMBL,
        KeyEvent.KEYCODE_BUTTON_THUMBR -> true

        else -> false
    }

    /**
     * 把一条按键事件直接投给主屏的 [FlutterView]（副屏收到手柄按键时转投回来用）。
     *
     * 双屏掌机会按「屏幕」投递按键：拉起副屏后系统焦点落在副屏窗口上，主屏
     * 即使仍然可见也收不到按键。副屏在 `dispatchKeyEvent` 里把事件转投到这里，
     * 主引擎的按键管线就能照常工作，用户不需要先点一下屏幕。
     *
     * 这里刻意直接调用 [FlutterView.dispatchKeyEvent]，而不是
     * `decorView.dispatchKeyEvent`：后者会先找窗口内「当前持焦视图」，主窗口
     * 焦点丢失时（从模拟器返回、刚拉起副屏）按键会落到 Activity 的默认处理上，
     * 根本到不了 Flutter。直接交给视图则始终走引擎的键盘通道。
     */
    internal fun deliverKeyToMain(event: KeyEvent): Boolean {
        return try {
            val decor = window.decorView
            val view = findFlutterView(decor)
            if (view != null) {
                view.dispatchKeyEvent(event)
            } else {
                decor.dispatchKeyEvent(event)
            }
        } catch (e: Exception) {
            Log.w("MainActivity", "转投按键失败", e)
            false
        }
    }

    /**
     * 把一条轴事件转投给手柄轴桥接（副屏收到摇杆 / hat 轴时用）。
     *
     * 与 [deliverKeyToMain] 同理：系统把手柄事件按「聚焦屏幕」投递，拉起副屏后
     * `AXIS_HAT_X/Y`、摇杆这类只产生 MotionEvent 的输入会全部落到副屏窗口上。
     * 副屏把它转投回来，主屏的 [GamepadAxisBridge] 才能照常把它翻译成方向键。
     */
    internal fun deliverMotionToMain(event: MotionEvent): Boolean {
        return try {
            gamepadAxisBridge?.handleMotionEvent(event) ?: false
        } catch (e: Exception) {
            Log.w("MainActivity", "转投轴事件失败", e)
            false
        }
    }

    /**
     * 「连按两次 B 退出应用」的落地：结束任务栈（副屏在此之前已经关掉）。
     *
     * 不能用 Dart 侧的 `SystemNavigator.pop()` 收尾：副屏是独立任务里的另一个
     * Activity，只 finish 主界面的话下屏仍会留在屏幕上，看起来像「退不出去」。
     */
    internal fun finishApp() {
        runCatching { finishAndRemoveTask() }
            .onFailure {
                Log.w("MainActivity", "finishAndRemoveTask 失败，退回 finish()", it)
                finish()
            }
    }

    /**
     * 把窗口输入焦点交还 [io.flutter.embedding.android.FlutterView]。
     *
     * Android 只把按键事件投递给「当前窗口内持有焦点的视图」。以下两种场景里
     * 主窗口可能没有任何视图持有焦点：
     *
     * 1. 冷启动时副屏 Activity 被拉起，输入焦点整体转移到副屏窗口；
     * 2. 从模拟器 / 系统设置等其它应用返回，窗口重新可见但焦点没有恢复。
     *
     * 此时手柄按键会被系统直接丢弃，表现为「手柄完全失灵，点一下屏幕才恢复」——
     * 触摸会让 `focusableInTouchMode` 的 FlutterView 重新拿到焦点。这里在窗口
     * 获得焦点的时机主动补一次 `requestFocus()`，不必再等用户摸屏。
     */
    internal fun restoreInputFocus() {
        val decor = window.decorView
        decor.post {
            try {
                val view = findFlutterView(decor)
                if (view != null && decor.isAttachedToWindow) {
                    if (!view.hasFocus()) view.requestFocus()
                } else if (!decor.hasFocus()) {
                    // FlutterView 还没挂上（首帧之前），交给装饰视图兜底。
                    decor.requestFocus()
                }
            } catch (e: Exception) {
                // 窗口尚未就绪时忽略，下一次焦点变化 / onResume 会重试。
            }
        }
    }

    /** 在视图树里找到承载 Flutter 渲染的 [FlutterView]（FlutterActivity 已不暴露该成员）。 */
    private fun findFlutterView(view: View): FlutterView? {
        if (view is FlutterView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findFlutterView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    /**
     * 关掉 Android 的 DPad 默认焦点高亮（整屏外面那圈绿线）。
     *
     * 手柄按方向键时 [FlutterView] 会拿到系统焦点，Android 26+ 会对「获得焦点
     * 的视图」绘制 `defaultFocusHighlight`（颜色取自 `colorControlHighlight`，
     * 很多掌机 ROM 是绿色），而 FlutterView 铺满整屏，于是看起来就是窗口四周
     * 套了一圈绿框。焦点环我们自己在 Flutter 里用 `FocusGlow` 画（更精确、可控），
     * 系统这层纯属重复，直接全树关掉。
     *
     * 主题里的 `android:defaultFocusHighlightEnabled=false` 已覆盖新建视图，
     * 这里再对已存在的视图补一刀（FlutterView 是在 configureFlutterEngine
     * 之后才加到窗口上的，theme 属性对它有效，但装饰视图需要显式设置）。
     */
    private fun suppressSystemFocusHighlight() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            window.decorView.defaultFocusHighlightEnabled = false
            disableFocusHighlightRecursively(window.decorView)
        } catch (e: Exception) {
            // 窗口尚未就绪时忽略，下次焦点变化会再补一次。
        }
    }

    private fun disableFocusHighlightRecursively(view: View) {
        view.defaultFocusHighlightEnabled = false
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                disableFocusHighlightRecursively(view.getChildAt(index))
            }
        }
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
        dualScreenBridge?.dispose()
        dualScreenBridge = DualScreenBridge(this, flutterEngine).also { it.attach() }
        gamepadAxisBridge?.dispose()
        gamepadAxisBridge = GamepadAxisBridge(flutterEngine.dartExecutor.binaryMessenger)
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
                        // Dart 侧只给「预置模拟器包名」请求图标，避免把上百个
                        // 应用的图标全部编码进通道拖慢首次加载。
                        val icons = (call.argument<List<*>>("icons"))
                            ?.filterIsInstance<String>()
                            ?.toSet()
                            ?: emptySet()
                        // 主页「已安装应用」分类需要全部图标；直接落盘返回路径，
                        // 避免上百张图以 Base64 走通道。
                        val allIcons = call.argument<Boolean>("allIcons") ?: false
                        val refresh = call.argument<Boolean>("refresh") ?: false
                        loadAppsAsync(icons, allIcons, refresh, result)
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

    /**
     * 在后台线程读取「已安装应用」列表，并在主线程回传结果。
     *
     * 这一步要遍历上百个应用、解码图标再编码成 PNG，一旦跑在主线程上就会
     * 把输入事件的分发一起堵住，系统于是弹出「应用无反应」（ANR）。改成
     * 后台线程 + 一分钟缓存后，启动阶段的主线程只做一次方法调用投递。
     */
    private fun loadAppsAsync(
        iconPackages: Set<String>,
        allIcons: Boolean,
        refresh: Boolean,
        result: MethodChannel.Result
    ) {
        // 只有「全部图标」这一种查询可以走缓存：另一条路径是给预置模拟器
        // 查 Base64 图标，字段不同，不能被同一份缓存串味。
        if (allIcons) {
            val cached = appsCache
            if (!refresh && cached != null &&
                SystemClock.elapsedRealtime() - appsCacheAt < APPS_CACHE_TTL_MS
            ) {
                result.success(cached)
                return
            }
        }
        appsExecutor.execute {
            val value: List<Map<String, String?>>? = try {
                listLaunchableApps(iconPackages, allIcons)
            } catch (error: Exception) {
                Log.e("MainActivity", "读取已安装应用失败", error)
                null
            }
            uiHandler.post {
                try {
                    if (value == null) {
                        result.error("list_failed", "读取已安装应用失败", null)
                    } else {
                        if (allIcons) {
                            appsCache = value
                            appsCacheAt = SystemClock.elapsedRealtime()
                        }
                        result.success(value)
                    }
                } catch (error: Exception) {
                    // 引擎 / 通道已销毁（页面退出、进程重启）：丢弃结果即可。
                    Log.w("MainActivity", "应用列表回传失败", error)
                }
            }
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
            // 走磁盘图标缓存的分支先探一次，命中就不必 loadIcon。
            val cachedPath = if (allIcons) iconCachePath(pkg) else null
            val drawable = if (cachedPath != null) {
                null
            } else if (allIcons || iconPackages.contains(pkg)) {
                try {
                    info.loadIcon(pm)
                } catch (e: Exception) {
                    null
                }
            } else {
                null
            }
            val icon = if (!allIcons) iconBase64(drawable) else null
            val iconPath = if (!allIcons) null else (cachedPath ?: iconFile(pkg, drawable))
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
    /** 已落盘的图标路径；没写过或文件为空时返回 null。 */
    private fun iconCachePath(pkg: String): String? {
        return try {
            val safeName = pkg.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val file = File(File(cacheDir, "app_icons"), "$safeName.png")
            if (file.isFile && file.length() > 0L) file.absolutePath else null
        } catch (e: Exception) {
            null
        }
    }

    private fun iconFile(pkg: String, drawable: Drawable?, size: Int = 144): String? {
        // 先看磁盘缓存：命中时不必再解码 Drawable（loadIcon 才是大头）。
        iconCachePath(pkg)?.let { return it }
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
            "aethersx2" -> {
                // 旧配置里 ARMSX2 曾被归入 AetherSX2 系：先按它真正支持的
                // ACTION_VIEW 启动，失败再退回 bootPath 兜底。
                if (isArmsx2Package(pkg)) {
                    builders.add { buildArmsx2Intent(pkg, activity, rom, extras) }
                }
                builders.add { buildAetherSx2Intent(pkg, activity, rom, extras) }
                // 类名对不上时，退到主 Activity 再试。
                builders.add { buildAetherSx2Intent(pkg, "", rom, extras, forceLauncher = true) }
            }
            // Citra / Azahar / Lime3DS：EmulationActivity + content:// + SelectedGame。
            // "gamepath" 是旧版本写下的标识，按同一套方式处理。
            "citra", "gamepath" -> {
                builders.add { buildCitraIntent(pkg, activity, rom, mime, extras) }
                // 类名对不上时，退一步把内容交给主 Activity 再试一次。
                builders.add { buildCitraIntent(pkg, "", rom, mime, extras, forceLauncher = true) }
            }
            // DraStic：data 必须是 file:// 绝对路径。
            "fileuri" -> {
                builders.add { buildFileUriIntent(pkg, activity, rom, extras) }
                builders.add { buildFileUriIntent(pkg, "", rom, extras, forceLauncher = true) }
            }
            else -> {
                // Citra 系改包名版本（Azahar RF 等）存的是通用模式：仍然先按
                // EmulationActivity 直载，失败再退回普通 ACTION_VIEW。
                if (isCitraFamilyPackage(pkg)) {
                    builders.add { buildCitraIntent(pkg, activity, rom, mime, extras) }
                    builders.add { buildCitraIntent(pkg, "", rom, mime, extras, forceLauncher = true) }
                }
                if (isAetherSx2Package(pkg)) {
                    builders.add { buildAetherSx2Intent(pkg, activity, rom, extras) }
                }
                // ARMSX2 的 intent-filter 只声明了 octet-stream，且需要
                // ClipData + 授权才能真正读取 FileProvider 的 URI。
                if (isArmsx2Package(pkg)) {
                    builders.add { buildArmsx2Intent(pkg, activity, rom, extras) }
                    // 渠道版可能改了类名，退回它自己的出口再试一次。
                    builders.add { buildArmsx2Intent(pkg, "", rom, extras) }
                }
                builders.add {
                    LaunchAttempt(
                        Intent(Intent.ACTION_VIEW).apply {
                            val uri = contentUri(rom)
                            setDataAndType(uri, mime)
                            clipData = ClipData.newRawUri(rom.name, uri)
                            setPackage(pkg)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            extras.forEach { (k, v) -> putExtra(k, v) }
                        },
                        direct = true
                    )
                }
            }
        }

        val tried = HashSet<String>()
        for (build in builders) {
            val attempt = try {
                build()
            } catch (e: Exception) {
                continue
            }
            val intent = attempt.intent
            if (pm.resolveActivity(intent, 0) == null) continue
            // 多个 builder 可能解析到同一个组件（例如都退回主 Activity），
            // 同一个组件只试一次，避免无意义的重复启动。
            val key = intent.component?.flattenToShortString() ?: intent.`package`.orEmpty()
            if (key.isNotEmpty() && !tried.add(key)) continue
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                startActivity(intent)
                return launchResult(
                    success = true,
                    direct = attempt.direct,
                    reason = if (attempt.direct) "ok" else if (mode == "retroarch") "core_unresolved" else "fallback",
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
     * ARMSX2 系包名。
     *
     * 官方包名是 `com.armsx2`；国内渠道分发版把 com 拼成了 come
     * （`come.nanodata.armsx2` / `.debug`），启动方式一致。
     */
    private fun isArmsx2Package(pkg: String): Boolean =
        pkg == "com.armsx2" || pkg == "com.armsx2.debug" ||
            pkg == "come.nanodata.armsx2" || pkg == "come.nanodata.armsx2.debug"

    /**
     * Citra 系包名判定，与 Dart 侧 `isCitraFamilyPackage` 保持一致。
     *
     * Azahar 的第三方构建 / 改包名版本（例如 Azahar RF）applicationId 常带
     * 后缀，白名单精确匹配不到就会落到通用 ACTION_VIEW，只打开模拟器主界面。
     * 这里按命名空间前缀识别，Activity 类名交给 [resolveTargetActivity] 探测。
     */
    private fun isCitraFamilyPackage(pkg: String): Boolean =
        pkg == "org.citra_emu.citra" || pkg == "org.citra_emu.citra.canary" ||
            pkg == "org.azahar_emu.azahar" || pkg == "io.github.lime3ds.android" ||
            pkg.startsWith("org.citra_emu.") ||
            pkg.startsWith("org.azahar_emu.") ||
            pkg.startsWith("io.github.lime3ds.") ||
            pkg.startsWith("io.github.azahar") ||
            pkg.contains("azahar") || pkg.contains("lime3ds")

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
        extras: Map<String, String>,
        forceLauncher: Boolean = false
    ): LaunchAttempt {
        // 不能硬编码 "$pkg.EmulationActivity"：PCSX2 的类名不一定这么叫，
        // 猜错时 resolveActivity 为 null，表现为「点了游戏只开主界面」。
        val targetActivity = resolveTargetActivity(
            pkg, activity, "EmulationActivity", forceLauncher
        ) ?: throw IllegalStateException("找不到可用的启动 Activity")
        val intent = Intent(Intent.ACTION_MAIN).apply {
            component = ComponentName(pkg, targetActivity)
            // 直接传绝对路径字符串，不要包成 Uri。
            putExtra("bootPath", rom.absolutePath)
            extras.forEach { (k, v) -> putExtra(k, v) }
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            addFlags(Intent.FLAG_ACTIVITY_NO_HISTORY)
        }
        // 退回主 Activity 时无法保证它真的读 bootPath，按「只打开主界面」上报。
        return LaunchAttempt(intent, direct = !forceLauncher)
    }

    /**
     * ARMSX2：通过 ACTION_VIEW + content:// 文档 URI 直接加载光盘镜像。
     *
     * 它虽然源自 PCSX2，但启动入口与 AetherSX2 不同：入口 Activity 是
     * `com.armsx2.Main`，读取 `intent.data`（其次 EXTRA_STREAM / ClipData /
     * `path|game|rom|uri`），**不读** `bootPath`。之前按 AetherSX2 的方式
     * 传 bootPath，结果只会打开模拟器主界面。
     *
     * 必须显式指定组件：清单里 BootSplashActivity、Main、MainActivity
     * （alias）都注册了同样的 ACTION_VIEW 过滤器，只 setPackage 会命中多个
     * 匹配项并弹出选择器。ClipData 与 GRANT_READ_URI_PERMISSION 缺一不可，
     * 否则目标应用打开 FileProvider URI 时会抛 SecurityException。
     */
    private fun buildArmsx2Intent(
        pkg: String,
        activity: String,
        rom: File,
        extras: Map<String, String>
    ): LaunchAttempt {
        val target = resolveTargetActivity(pkg, activity, "Main")
            ?: throw IllegalStateException("找不到 ARMSX2 的启动 Activity")
        val uri = contentUri(rom)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            component = ComponentName(pkg, target)
            // 必须给 octet-stream：ARMSX2 的 filter 只声明了 ISO / gzip /
            // octet-stream，给 */* 时无法命中。
            setDataAndType(uri, "application/octet-stream")
            clipData = ClipData.newRawUri(rom.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            extras.forEach { (k, v) -> putExtra(k, v) }
        }
        return LaunchAttempt(intent, direct = true)
    }

    /**
     * Citra / Azahar / Lime3DS：EmulationActivity 从 Intent 的 data
     * （content:// 文档 URI）打开游戏，`SelectedGame` / `SelectedTitle`
     * 两个 extra 用于标题回显。
     *
     * 这些应用的主 Activity 只负责游戏列表，普通 ACTION_VIEW 会被忽略。
     * 另外，旧实现只传 `GamePath` 绝对路径也是错的：Citra 的 GameHelper
     * 用 `data ?: Uri.parse(SelectedGame)` 交给 ContentResolver 打开文件
     * 描述符，根本不读 GamePath，表现同样是「只打开主界面」。
     */
    private fun buildCitraIntent(
        pkg: String,
        activity: String,
        rom: File,
        mime: String,
        extras: Map<String, String>,
        forceLauncher: Boolean = false
    ): LaunchAttempt {
        val target = resolveTargetActivity(pkg, activity, "EmulationActivity", forceLauncher)
            ?: throw IllegalStateException("找不到可用的启动 Activity")
        val uri = contentUri(rom)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            component = ComponentName(pkg, target)
            setDataAndType(uri, mime.ifBlank { "application/octet-stream" })
            // ClipData 让授权在 Android 5.0+ 上随 Intent 一起传递。
            clipData = ClipData.newRawUri(rom.name, uri)
            putExtra("SelectedGame", uri.toString())
            putExtra("SelectedTitle", rom.nameWithoutExtension)
            // 兼容极少数仍读 GamePath 的旧分支；官方 Citra/Azahar 会忽略。
            putExtra("GamePath", rom.absolutePath)
            extras.forEach { (k, v) -> putExtra(k, v) }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        // 退回主 Activity 时无法保证它真的读 data，按「只打开主界面」上报。
        return LaunchAttempt(intent, direct = !forceLauncher)
    }

    /**
     * DraStic：把 ROM 绝对路径以 `file://` 形式放进 data。
     *
     * DraStic 会把 data 交给 File 解析，拿到 FileProvider 的 content://
     * （`content://com.retroengine.app.fileprovider/...`）时还原不出真实
     * 路径，于是弹「unable to open game from content://...」。换成 file://
     * 才能直载 —— 代价是必须豁免 FileUriExposed 检查，目标应用拿到路径后
     * 自己按存储权限读文件。
     */
    private fun buildFileUriIntent(
        pkg: String,
        activity: String,
        rom: File,
        extras: Map<String, String>,
        forceLauncher: Boolean = false
    ): LaunchAttempt {
        try {
            // `StrictMode.disableDeathOnFileUriExposure()` 是隐藏 API，编译期不可见。
            // 它做的事就是清掉 VmPolicy 里的 DEATH_ON_FILE_URI_EXPOSURE 惩罚，
            // 这里装一份不含该惩罚的空策略即可等效豁免，且不用碰反射黑名单。
            StrictMode.setVmPolicy(StrictMode.VmPolicy.Builder().build())
        } catch (e: Exception) {
            // 策略已被冻结等极端情况忽略，最坏结果仍是 file:// 被拦截。
        }
        val target = resolveTargetActivity(pkg, activity, "DraSticActivity", forceLauncher)
            ?: throw IllegalStateException("找不到可用的启动 Activity")
        val intent = Intent(Intent.ACTION_VIEW).apply {
            component = ComponentName(pkg, target)
            setData(Uri.fromFile(rom))
            extras.forEach { (k, v) -> putExtra(k, v) }
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        // 退回主 Activity 时无法保证它真的读 data，按「只打开主界面」上报。
        return LaunchAttempt(intent, direct = !forceLauncher)
    }

    /**
     * 解析「应当接收 ROM 的 Activity」类名。
     *
     * 优先用配置里显式指定的（支持 `.DraSticActivity` 这种相对写法），其次按
     * 类名后缀在清单里找（EmulationActivity / DraSticActivity），最后退回应用
     * 的启动 Activity —— 有些分支把入口就做在主界面上，只能退而求其次。
     */
    private fun resolveTargetActivity(
        pkg: String,
        explicit: String,
        suffix: String?,
        forceLauncher: Boolean = false
    ): String? {
        if (!forceLauncher) {
            val requested = explicit.trim()
            if (requested.isNotEmpty()) {
                val full = when {
                    requested.startsWith(".") -> pkg + requested
                    requested.contains('.') -> requested
                    else -> "$pkg.$requested"
                }
                // 配置里写错类名（应用升级后改了包结构）时不能死磕，
                // 否则会直接落到「打不开」；继续按后缀在清单里找一遍。
                if (activityExists(pkg, full)) return full
            }
            if (suffix != null) {
                findActivityEndingWith(pkg, suffix)?.let { return it }
            }
        }
        return try {
            packageManager.getLaunchIntentForPackage(pkg)?.component?.className
        } catch (e: Exception) {
            null
        }
    }

    /** 该类名在目标应用清单里是否真的存在（含未导出的 Activity）。 */
    private fun activityExists(pkg: String, className: String): Boolean = try {
        packageManager.getActivityInfo(ComponentName(pkg, className), 0)
        true
    } catch (e: Exception) {
        false
    }

    /** 在该应用内查找类名以 [suffix] 结尾的 Activity（不同分支类名略有差异）。 */
    private fun findActivityEndingWith(pkg: String, suffix: String): String? {
        return try {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(pkg, PackageManager.GET_ACTIVITIES)
                .activities
                ?.mapNotNull { it.name }
                ?.firstOrNull { it.substringAfterLast('.').endsWith(suffix) }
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