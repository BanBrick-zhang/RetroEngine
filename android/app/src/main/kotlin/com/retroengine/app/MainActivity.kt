package com.retroengine.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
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
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.retroengine.app/permission"
        private const val SYNC_CHANNEL_ID = "save_sync"
        private const val SYNC_NOTIFICATION_ID = 1001
    }

    /** 手柄「轴」形式的方向输入桥接（十字键被报成 hat / 摇杆轴时）。 */
    private var gamepadAxisBridge: GamepadAxisBridge? = null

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
        // 从其它应用返回时窗口焦点可能没有落回 FlutterView，
        // 手柄按键会被系统丢掉（见 restoreInputFocus）。回到前台后立刻抢回来。
        restoreInputFocus()
    }

    override fun onDestroy() {
        gamepadAxisBridge?.dispose()
        gamepadAxisBridge = null
        super.onDestroy()
    }

    /**
     * 窗口重新获得焦点时再隐藏一次系统栏。
     *
     * 从系统设置页、权限弹窗返回后，Android 会把状态栏和导航栏还原；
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
     * 冷启动 / 从后台回来时，窗口里可能没有任何视图持有焦点（焦点还没落到
     * [FlutterView] 上）。此时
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
     * 把一条按键事件直接投给 [FlutterView]。
     *
     * 这里刻意直接调用 [FlutterView.dispatchKeyEvent]，而不是
     * `decorView.dispatchKeyEvent`：后者会先找窗口内「当前持焦视图」，主窗口
     * 焦点丢失时（从模拟器返回等）按键会落到 Activity 的默认处理上，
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
     * 「连按两次 B 退出应用」的落地：结束任务栈。
     *
     * 用 `finishAndRemoveTask()` 而不是只 `finish()`，确保任务栈被完整清理，
     * 下次冷启动是全新进程。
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
     * 1. 从模拟器 / 系统设置等其它应用返回，窗口重新可见但焦点没有恢复；
     * 2. 冷启动早期 FlutterView 尚未挂载完成。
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
}
