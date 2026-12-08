package com.retroengine.app

import android.app.ActivityManager
import android.app.ActivityOptions
import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.lang.ref.WeakReference
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

/**
 * 双屏异显桥接，结构参考 SaveDeck 1.6.4 的 `j.e` + `CompanionActivity`。
 *
 * 主屏 FlutterActivity 持有本类：找到第二块屏幕，用
 * `ActivityOptions#setLaunchDisplayId` 在其上启动 [SecondaryDisplayActivity]，
 * 后者承载第二个 Flutter 引擎（`lib/secondary_main.dart` 的 `secondaryMain`）。
 *
 * 旧实现在副屏上反复拉起 Activity、失败后销毁重建引擎，最终闪退。四个根本修复：
 *
 * 1. 启动前用 `ActivityManager#isActivityStartAllowedOnDisplay` 做系统级裁决，
 *    被拒即记原因并停下，绝不重试（旧实现的重试风暴是闪退主因）。
 * 2. 每次启动带 UUID 会话令牌，副屏 Activity 令牌不符就自行 `finishAndRemoveTask()`。
 * 3. 显示器事件按 id 去重 + 32ms 合并，只有目标屏真的变化才动界面。
 * 4. 引擎交由 [FlutterEngineCache] 托管，Activity 销毁不会连带销毁引擎，
 *    消除「FlutterView 仍挂着就 destroy」的原生崩溃。
 */
class DualScreenBridge(
    private val activity: FlutterActivity,
    mainEngine: FlutterEngine,
) : DisplayManager.DisplayListener {

    companion object {
        private const val TAG = "DualScreenBridge"
        private const val MAIN_CHANNEL = "com.retroengine.app/dual_screen"
        private const val SECONDARY_CHANNEL = "com.retroengine.app/dual_screen_secondary"
        private const val SECONDARY_ENTRYPOINT = "secondaryMain"

        /** 副屏引擎在 [FlutterEngineCache] 中的键。 */
        const val SECONDARY_ENGINE_ID = "com.retroengine.app/secondary_engine"

        private const val APPLY_DEBOUNCE_MS = 32L
        private const val LAUNCH_TIMEOUT_MS = 5000L
        private const val FIRST_FRAME_TIMEOUT_MS = 6000L
        private const val ENGINE_DESTROY_DELAY_MS = 600L

        /** 诊断时间线保留条数。 */
        private const val TIMELINE_LIMIT = 60

        /**
         * 副屏链路各阶段的诊断错误码。
         *
         * 报错文案只说明现象，真正的定位靠这串码：
         * - E01 无第二块屏（系统处于镜像模式 / 未暴露扩展屏）
         * - E02 系统拒绝在该屏启动 Activity
         * - E03 startActivity 抛异常
         * - E04 界面启动超时（Activity 没回连）
         * - E05 副屏引擎创建失败（Java 侧异常）
         * - E06 引擎起来了但 Dart 入口没执行（entrypoint 找不到 / 引擎启动失败）
         * - E07 Dart 已启动但通道没就绪（启动过程中抛异常）
         * - E08 Dart 已就绪但渲染不出首帧（视图 / 渲染阶段）
         * - E09 界面落在了错误的屏幕
         * - E10 连续失败，已停止自动重试
         * - E11 异常引擎已销毁，等待重建
         */
        private object Codes {
            const val NO_DISPLAY = "E01"
            const val START_REJECTED = "E02"
            const val START_THREW = "E03"
            const val ACTIVITY_TIMEOUT = "E04"
            const val ENGINE_CREATE = "E05"
            const val DART_NOT_BOOTED = "E06"
            const val DART_BOOT_NO_READY = "E07"
            const val READY_NO_FRAME = "E08"
            const val WRONG_DISPLAY = "E09"
            const val LOOP_STOPPED = "E10"
            const val ENGINE_RESET = "E11"
            const val STAGE = "E00"
        }

        @Volatile
        private var liveRef: WeakReference<DualScreenBridge>? = null

        internal fun bridge(): DualScreenBridge? = liveRef?.get()
    }

    private val timeFormat = SimpleDateFormat("HH:mm:ss.SSS", Locale.US)

    /** 诊断时间线，只保留最近 [TIMELINE_LIMIT] 条。 */
    private val timeline = ArrayDeque<String>()

    private var errorCode: String? = null
    private var errorDetail: String? = null

    /** 引擎在「没出首帧」时被判定为坏引擎，需要销毁重建，不能被下次复用。 */
    private var engineBroken = false
    private var engineGeneration = 0

    // 各阶段时间戳（0 表示尚未到达），用于诊断「卡在哪一步」。
    private var entrypointAt = 0L
    private var bootAt = 0L
    private var channelReadyAt = 0L
    private var attachedAt = 0L
    private var firstFrameAt = 0L

    private val handler = Handler(Looper.getMainLooper())
    private val displayManager =
        activity.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val mainChannel = MethodChannel(mainEngine.dartExecutor.binaryMessenger, MAIN_CHANNEL)
    private var secondaryChannel: MethodChannel? = null
    private var hostRef: WeakReference<SecondaryDisplayActivity>? = null

    /** 最近一次接管过的副屏 Activity，用于确认它真的走完 onDestroy 再销毁引擎。 */
    private var lastHostRef: WeakReference<SecondaryDisplayActivity>? = null

    /** 用户是否开启了双屏异显（只表示意图，不代表已展示成功）。 */
    private var enabled = false

    /** 副屏 Activity 已在正确屏幕上接管。 */
    private var attached = false

    /** 副屏被系统/用户关闭后置 true：用户重新开关或显示器变化前不再自动拉起。 */
    private var dismissed = false

    private var session: String? = null
    private var targetDisplayId = -1
    private var preferredDisplayId = -1
    private var frameSeen = false
    private var lastSecondaryError: String? = null
    private var lastPayload: String? = null
    private var lastPushedPayload: String? = null
    private var lastMediaSound: Boolean? = null
    private var lastHostForeground: Boolean? = null
    private var lastKnownCount = -1
    private var applyScheduled = false
    private var launchToken: Runnable? = null
    private var destroyed = false

    /** 主屏当前是否可见，用于区分「主屏在后台时被系统回收」和「用户主动关闭」。 */
    private var hostVisible = true

    /** 主屏在后台期间副屏被回收：回前台时补展示一次。 */
    private var retryOnResume = false

    /**
     * 拉起模拟器时临时收起副屏（不改变用户的开启意图）。
     *
     * 置位期间 [apply] 直接返回，避免显示器事件把副屏又拉起来；主屏回到前台
     * 后由 [onHostResume] 复位并自动恢复。
     */
    private var suspended = false

    /** 连续未出首帧的启动次数，用于给自动重试封顶，杜绝启动失败死循环。 */
    private var failStreak = 0

    /** 已发出 startActivity、但副屏 Activity 尚未回连。用于避免重复启动。 */
    private var launching = false

    // ------------------------------------------------------------------
    // 生命周期
    // ------------------------------------------------------------------

    fun attach() {
        liveRef = WeakReference(this)
        mainChannel.setMethodCallHandler { call, result ->
            // 通道回调中绝不能抛出未捕获异常，否则会直接杀掉主进程。
            try {
                when (call.method) {
                    "displayCount" -> result.success(totalScreenCount())
                    "diagnose" -> result.success(
                        mapOf(
                            "count" to totalScreenCount(),
                            "displays" to allDisplayInfo(),
                        ),
                    )
                    // 完整诊断快照：错误码 + 各阶段时间戳 + 引擎状态 + 时间线。
                    // 副屏黑屏时设置页靠它把「卡在哪一步」摊开，便于定位。
                    "diagnostics" -> result.success(diagnostics())
                    "show" -> result.success(show(call.argument<Int>("displayId")))
                    // 拉起模拟器前临时收起副屏：把副屏窗口还给系统桌面，
                    // 主屏回到前台后自动恢复。
                    "suspend" -> {
                        suspendForGame()
                        result.success(true)
                    }
                    "hide" -> {
                        hide()
                        result.success(mapOf("ok" to true, "reason" to "closed", "message" to ""))
                    }
                    // 主界面「连按两次 B 退出应用」：副屏是独立任务里的另一个
                    // Activity，Dart 侧 SystemNavigator.pop() 只会 finish 主屏，
                    // 下屏会继续留在屏幕上。统一交给原生收尾。
                    "quit" -> {
                        quitApp()
                        result.success(true)
                    }
                    "update" -> {
                        lastPayload = call.argument<String>("payload")
                        pushPayload(force = false)
                        result.success(true)
                    }
                    "mediaSound" -> {
                        (call.arguments as? Boolean)?.let { lastMediaSound = it }
                        forwardToSecondary("mediaSound", lastMediaSound)
                        result.success(true)
                    }
                    "hostForeground" -> {
                        (call.arguments as? Boolean)?.let { lastHostForeground = it }
                        forwardToSecondary("hostForeground", lastHostForeground)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Throwable) {
                Log.e(TAG, "处理 ${call.method} 失败", error)
                result.error("bridge_error", error.message, null)
            }
        }
        displayManager.registerDisplayListener(this, handler)
        lastKnownCount = totalScreenCount()
    }

    fun dispose() {
        if (destroyed) return
        destroyed = true
        mainChannel.setMethodCallHandler(null)
        runCatching { displayManager.unregisterDisplayListener(this) }
            .onFailure { Log.w(TAG, "注销显示器监听失败", it) }
        handler.removeCallbacksAndMessages(null)
        enabled = false
        val host = hostRef?.get()
        hostRef = null
        attached = false
        targetDisplayId = -1
        session = null
        if (host != null && !host.isFinishing) {
            runCatching { host.finishAndRemoveTaskCompat() }
                .onFailure { Log.w(TAG, "关闭副屏失败", it) }
        }
        // 副屏 View 还挂在引擎上，必须等 detach 之后再销毁。
        handler.postDelayed({ destroySecondaryEngine() }, ENGINE_DESTROY_DELAY_MS)
        liveRef = null
    }

    fun onHostResume() {
        hostVisible = true
        if (!enabled || destroyed) return
        // 从模拟器 / 其它应用回到前台：把进游戏前收起的副屏恢复出来。
        if (suspended) {
            suspended = false
            dismissed = false
            retryOnResume = false
            record(Codes.STAGE, "回到前台，恢复副屏")
            scheduleApply()
            return
        }
        if (attached) {
            pushPayload(force = true)
            return
        }
        if (!dismissed) {
            scheduleApply()
            return
        }
        // 主屏在后台时副屏被系统回收：回前台补展示一次，但连续失败两次后
        // 停止自动重试，避免「启动失败 → 重试 → 再失败」的死循环。
        if (retryOnResume && failStreak < 2) {
            retryOnResume = false
            dismissed = false
            scheduleApply()
        }
    }

    fun onHostPause() {
        hostVisible = false
    }

    /**
     * 把「视图焦点」交还主屏。
     *
     * 副屏窗口是可聚焦的（见 [SecondaryDisplayActivity]），系统会把按键投给
     * 副屏窗口；副屏在 `dispatchKeyEvent` 里转投回主屏的同时也会调用这里，
     * 让主屏的 [io.flutter.embedding.android.FlutterView] 保持持有焦点，
     * 用户触摸主屏 / 从模拟器返回后手柄都能直接生效。
     */
    internal fun focusMainWindow() {
        if (destroyed) return
        (activity as? MainActivity)?.restoreInputFocus()
    }

    /** 把被系统投递到副屏的按键转投回主屏视图树。 */
    internal fun deliverKeyToMain(event: KeyEvent): Boolean {
        if (destroyed) return false
        return (activity as? MainActivity)?.deliverKeyToMain(event) ?: false
    }

    /**
     * 把被系统投递到副屏的摇杆 / hat 轴事件转投回主屏。
     *
     * 这类输入不会变成 KeyEvent，只能由主屏的 [GamepadAxisBridge] 读轴、判方向。
     */
    internal fun deliverMotionToMain(event: MotionEvent): Boolean {
        if (destroyed) return false
        return (activity as? MainActivity)?.deliverMotionToMain(event) ?: false
    }

    // ------------------------------------------------------------------
    // 副屏 Activity 回连（主线程同步调用）
    // ------------------------------------------------------------------

    internal fun accepts(token: String?): Boolean =
        !destroyed && token != null && token == session

    internal fun onSecondaryAttached(host: SecondaryDisplayActivity) {
        cancelLaunchTimeout()
        hostRef = WeakReference(host)
        attached = true
        launching = false
        dismissed = false
        frameSeen = false
        lastPushedPayload = null
        attachedAt = now()
        lastHostRef = WeakReference(host)
        record(Codes.STAGE, "副屏 Activity 已接管 display=$targetDisplayId")
        pushPayload(force = true)
        notifySecondaryReady()
        // 副屏拉起的那一刻系统焦点会转到副屏窗口：立刻交还主屏，
        // 保证冷启动后手柄一开始就作用在主屏上。
        focusMainWindow()
        if (isEngineDisplayingUi()) markFrame()

        val pendingSession = session
        handler.postDelayed({
            if (destroyed || session != pendingSession) return@postDelayed
            if (hostRef?.get() !== host || frameSeen) return@postDelayed
            reportFrameTimeout()
        }, FIRST_FRAME_TIMEOUT_MS)
    }

    /**
     * 窗口挂上但迟迟没有首帧：按阶段给出确定性的错误码，而不是笼统的
     * 「引擎启动异常」。
     *
     * 三个分支互斥，正好把问题锁死在某一层：
     * - 没收到 `boot`：Dart 入口根本没执行（entrypoint 不在 root library、
     *   引擎启动失败），Activity 只是显示了一张空白 FlutterView；
     * - 收到 `boot` 没有 `ready`：Dart 跑起来了，但通道挂上前就崩了；
     * - 收到 `ready` 没有首帧：Dart 侧正常，问题在渲染 / 视图层。
     */
    private fun reportFrameTimeout() {
        val code: String
        val reason: String
        when {
            cachedEngine() == null -> {
                code = Codes.ENGINE_CREATE
                reason = "副屏引擎已不可用。"
            }
            bootAt <= 0 -> {
                code = Codes.DART_NOT_BOOTED
                reason = "副屏引擎没有执行 Dart 入口（$SECONDARY_ENTRYPOINT），" +
                    "界面只能显示空白窗口。"
            }
            channelReadyAt <= 0 -> {
                code = Codes.DART_BOOT_NO_READY
                reason = "副屏 Dart 已启动，但通道未就绪（启动过程中抛出异常）。"
            }
            else -> {
                code = Codes.READY_NO_FRAME
                reason = "副屏 Dart 已就绪，但 ${FIRST_FRAME_TIMEOUT_MS / 1000} 秒内没有渲染出画面。"
            }
        }
        setError(code, reason)
        notifySecondaryFrameMissing(
            code,
            "$reason 诊断码 $code，" +
                "可在「设置 · 双屏异显 · 诊断信息」中查看详细状态。",
        )
        // 复用一个「引擎在、但永远不出帧」的实例毫无意义：销毁它，下次开启
        // 重新创建。旧实现正是反复复用坏引擎，才会「怎么开都没画面」。
        recycleBrokenEngine()
    }

    internal fun onSecondaryDetached(host: SecondaryDisplayActivity, configChange: Boolean) {
        if (hostRef?.get() !== host) return
        val healthy = frameSeen
        hostRef = null
        attached = false
        frameSeen = false
        lastPushedPayload = null
        Log.i(TAG, "副屏已销毁 configChange=$configChange healthy=$healthy")
        if (configChange && enabled) {
            scheduleApply()
            return
        }
        targetDisplayId = -1
        if (healthy) {
            failStreak = 0
        } else {
            failStreak++
        }
        notifySecondaryHidden()

        // 主屏在后台（例如正在玩模拟器）时副屏被系统回收：回前台补展示。
        if (!hostVisible && enabled && failStreak < 2) {
            retryOnResume = true
            dismissed = false
            return
        }
        dismissed = true
        if (!healthy && failStreak >= 2) {
            setError(Codes.LOOP_STOPPED, "连续 $failStreak 次未出首帧")
            notifySecondaryFrameMissing(
                Codes.LOOP_STOPPED,
                "副屏界面连续 $failStreak 次启动后自动退出，已停止自动重试。" +
                    "请在设置页关闭再开启双屏异显。",
            )
        }
    }

    /** 系统把副屏 Activity 放到了别的屏幕上：不重试，只上报原因。 */
    internal fun onSecondaryRejectedOnDisplay(actualDisplayId: Int, expectedDisplayId: Int) {
        cancelLaunchTimeout()
        hostRef = null
        attached = false
        launching = false
        targetDisplayId = -1
        dismissed = true
        val message = "系统未允许在副屏 (id=$expectedDisplayId) 上启动界面，" +
            "实际落在 id=$actualDisplayId。请把系统「显示」中的多屏模式切为扩展/独立显示。"
        Log.w(TAG, message)
        setError(Codes.WRONG_DISPLAY, "expected=$expectedDisplayId actual=$actualDisplayId")
        record(Codes.WRONG_DISPLAY, message)
        notifySecondaryFrameMissing(Codes.WRONG_DISPLAY, message)
    }

    // ------------------------------------------------------------------
    // DisplayManager 回调
    // ------------------------------------------------------------------

    override fun onDisplayAdded(displayId: Int) {
        notifyDisplaysChanged()
        scheduleApply()
    }

    override fun onDisplayRemoved(displayId: Int) {
        if (displayId == targetDisplayId) {
            dismissHost(notify = true)
            targetDisplayId = -1
        }
        notifyDisplaysChanged()
    }

    /** 副屏点亮/熄屏时该回调每秒可达数十次，按要求去重后才动作。 */
    override fun onDisplayChanged(displayId: Int) {
        notifyDisplaysChanged()
        if (!enabled || destroyed || dismissed || suspended) return
        if (displayId == targetDisplayId && attached) return
        scheduleApply()
    }

    // ------------------------------------------------------------------
    // 开关
    // ------------------------------------------------------------------

    private fun show(requestedDisplayId: Int?): Map<String, Any?> {
        if (requestedDisplayId != null) preferredDisplayId = requestedDisplayId
        enabled = true
        dismissed = false
        suspended = false
        retryOnResume = false
        lastSecondaryError = null
        errorCode = null
        errorDetail = null
        record(Codes.STAGE, "用户开启双屏异显（requested=${requestedDisplayId ?: "auto"}）")
        // frameSeen 只在真正 (重新) 启动时归零，避免把已有画面的副屏误判为失败。

        val display = pickDisplay()
        if (display == null) {
            dismissed = true
            val message = if (totalScreenCount() > 1) {
                "检测到第二块屏幕，但系统不允许在其上启动界面（可能处于镜像模式，" +
                    "或被厂商双屏服务独占）。请在系统「显示」中切换为扩展模式后重新开启。"
            } else {
                "未检测到第二块屏幕。若掌机确有副屏，请把系统双屏模式从「镜像」" +
                    "切换为「扩展 / 独立显示」后重试。"
            }
            setError(Codes.NO_DISPLAY, "count=${totalScreenCount()}")
            notifySecondaryFrameMissing(Codes.NO_DISPLAY, message)
            return showResult(false, "no_display", message, null)
        }

        targetDisplayId = display.displayId
        scheduleApply(immediate = true)
        return showResult(true, "starting", "", display)
    }

    /**
     * 临时收起副屏：把副屏窗口还给系统桌面。
     *
     * 触发时机有二：拉起模拟器前、以及主屏退到后台时。与 [hide] 的区别是
     * 「意图不变」——[enabled] 保持 true，也不置 [dismissed]，只打上 [suspended]
     * 标记挡住自动拉起；主屏回到前台后由 [onHostResume] 自动恢复，从而避免副屏
     * 在后台 / 游戏期间一直停在 App 的固定画面上。
     */
    private fun suspendForGame() {
        if (destroyed || !enabled) return
        suspended = true
        retryOnResume = false
        dismissed = false
        record(Codes.STAGE, "主屏退到后台 / 拉起模拟器，临时收起副屏")
        // 副屏 Activity 会被 finish，屏幕回落到系统桌面。
        dismissHost(notify = true)
    }

    private fun hide() {
        enabled = false
        dismissed = true
        suspended = false
        retryOnResume = false
        failStreak = 0
        handler.removeCallbacksAndMessages(null)
        dismissHost(notify = false)
        // 副屏 Activity 的 FlutterView 还没 detach，延迟销毁引擎。
        handler.postDelayed({ destroySecondaryEngine() }, ENGINE_DESTROY_DELAY_MS)
        lastPushedPayload = null
        Log.i(TAG, "用户关闭双屏异显")
    }

    /**
     * 退出整个应用（主界面「连按两次 B」）。
     *
     * 顺序很重要：先把副屏 Activity 关掉，等它真正走完 onDestroy，再结束主界面。
     * 否则主屏 finish 后副屏会继续留在第二块屏幕上，用户看到的是「退出没反应」。
     * 这里不再安排引擎销毁 —— 应用整体退出，进程随后由系统回收，跳过销毁反而
     * 可以避免「FlutterView 还挂着就 destroy」的竞态。
     */
    private fun quitApp() {
        if (destroyed) return
        record(Codes.STAGE, "用户确认退出应用")
        enabled = false
        dismissed = true
        suspended = false
        retryOnResume = false
        failStreak = 0
        cancelLaunchTimeout()
        dismissHost(notify = false)

        var attempts = 0
        val finish = object : Runnable {
            override fun run() {
                if (destroyed) return
                val host = lastHostRef?.get()
                if (host != null && !host.isDestroyed && attempts < 20) {
                    attempts += 1
                    handler.postDelayed(this, 50L)
                    return
                }
                (activity as? MainActivity)?.finishApp()
            }
        }
        // 留出一小段让副屏 Activity 完成销毁（它的 FlutterView 正在 detach）。
        handler.postDelayed(finish, 50L)
    }

    // ------------------------------------------------------------------
    // 主流程：把状态收敛到目标显示器
    // ------------------------------------------------------------------

    /** 合并密集事件，同一批次只处理最后一次。 */
    private fun scheduleApply(immediate: Boolean = false) {
        if (destroyed || applyScheduled) return
        applyScheduled = true
        handler.postDelayed(
            {
                applyScheduled = false
                apply()
            },
            if (immediate) 0L else APPLY_DEBOUNCE_MS,
        )
    }

    private fun apply() {
        if (destroyed) return
        if (!enabled) {
            dismissHost(notify = false)
            return
        }
        if (dismissed) return
        // 进游戏期间副屏已交还系统桌面，等待主屏回到前台再恢复。
        if (suspended) return

        val display = pickDisplay()
        if (display == null) {
            dismissHost(notify = true)
            return
        }

        // 目标屏没变、界面还活着（或正在启动中）：只补内容，绝不重建。
        if (display.displayId == targetDisplayId &&
            (attached || launching || hostRef?.get() != null)
        ) {
            pushPayload(force = true)
            return
        }

        dismissHost(notify = true)
        targetDisplayId = display.displayId
        launchOn(display)
    }

    private fun launchOn(display: Display) {
        // 上一轮被判成坏引擎：先彻底丢掉，绝不能再用同一份实例启动。
        // 旧实现在这里直接复用缓存引擎，于是「重开一次还是黑屏」。
        if (engineBroken) tearDownSecondaryEngine("坏引擎重建")
        if (ensureSecondaryEngine() == null) {
            dismissed = true
            targetDisplayId = -1
            setError(Codes.ENGINE_CREATE, "FlutterEngine 创建失败")
            notifySecondaryFrameMissing(
                Codes.ENGINE_CREATE,
                "副屏引擎初始化失败，请重启应用后重试。",
            )
            return
        }

        val token = UUID.randomUUID().toString()
        val intent = Intent(activity, SecondaryDisplayActivity::class.java).apply {
            putExtra(SecondaryDisplayActivity.EXTRA_DISPLAY_ID, display.displayId)
            putExtra(SecondaryDisplayActivity.EXTRA_SESSION, token)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        }

        // 关键：先问系统这块屏到底允不允许起 Activity，被拒就收工。
        if (!isStartAllowedOn(display.displayId, intent)) {
            dismissed = true
            targetDisplayId = -1
            setError(Codes.START_REJECTED, "display=${display.displayId} name=${display.name}")
            notifySecondaryFrameMissing(
                Codes.START_REJECTED,
                "系统不允许在「${display.name}」(id=${display.displayId}) 上启动界面。" +
                    "该屏可能是镜像屏或被厂商双屏服务独占，请改为扩展模式后重试。",
            )
            return
        }

        session = token
        attached = false
        launching = true
        frameSeen = false
        lastPushedPayload = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                activity.startActivity(
                    intent,
                    ActivityOptions.makeBasic().setLaunchDisplayId(display.displayId).toBundle(),
                )
            } else {
                // API 26 以下无法指定启动屏幕，交给系统自行裁决：
                // 界面若落在主屏，SecondaryDisplayActivity 会以「屏幕不符」退出。
                activity.startActivity(intent)
            }
            Log.i(
                TAG,
                "副屏启动 display=${display.displayId} name=${display.name} " +
                    "state=${display.state} flags=${display.flags}",
            )
        } catch (error: Throwable) {
            Log.e(TAG, "副屏启动失败 display=${display.displayId}", error)
            session = null
            launching = false
            dismissed = true
            targetDisplayId = -1
            setError(Codes.START_THREW, "${error.javaClass.simpleName}: ${error.message}")
            notifySecondaryFrameMissing(
                Codes.START_THREW,
                "无法在副屏启动界面：${error.message ?: error.javaClass.simpleName}。" +
                    "请确认系统把副屏设为扩展而非镜像。",
            )
            return
        }

        cancelLaunchTimeout()
        launchToken = Runnable {
            if (destroyed || session != token || attached) return@Runnable
            Log.w(TAG, "副屏界面 ${LAUNCH_TIMEOUT_MS}ms 内未启动 display=${display.displayId}")
            session = null
            launching = false
            targetDisplayId = -1
            dismissed = true
            setError(Codes.ACTIVITY_TIMEOUT, "display=${display.displayId}")
            notifySecondaryFrameMissing(
                Codes.ACTIVITY_TIMEOUT,
                "副屏界面启动超时，无法在第二块屏幕上显示。",
            )
        }.also { handler.postDelayed(it, LAUNCH_TIMEOUT_MS) }
    }

    private fun cancelLaunchTimeout() {
        launchToken?.let { handler.removeCallbacks(it) }
        launchToken = null
    }

    private fun dismissHost(notify: Boolean) {
        cancelLaunchTimeout()
        val host = hostRef?.get()
        hostRef = null
        attached = false
        launching = false
        frameSeen = false
        lastPushedPayload = null
        session = null
        if (host != null && !host.isFinishing) {
            runCatching { host.finishAndRemoveTaskCompat() }
                .onFailure { Log.w(TAG, "关闭副屏失败", it) }
        }
        if (notify) notifySecondaryHidden()
    }

    // ------------------------------------------------------------------
    // 显示器选择
    // ------------------------------------------------------------------

    private fun mainDisplayId(): Int = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity.display?.displayId ?: Display.DEFAULT_DISPLAY
        } else {
            @Suppress("DEPRECATION")
            val legacy: Int = activity.windowManager.defaultDisplay.displayId
            legacy
        }
    } catch (error: Exception) {
        Display.DEFAULT_DISPLAY
    }

    /**
     * 选出副屏，分四轮降低要求，全部以
     * `isActivityStartAllowedOnDisplay` 为硬门槛：
     * 1. 用户手动指定；2. presentation 扩展屏（或 id==0）；3. 任意可启动副屏；
     * 4. 熄屏的副屏（部分双屏掌机无人绘制时把 state 报成 OFF）。
     */
    private fun pickDisplay(): Display? {
        val mainId = mainDisplayId()
        val displays = try {
            displayManager.displays
        } catch (error: Exception) {
            Log.w(TAG, "读取显示器列表失败", error)
            return null
        }.filter { it.displayId != mainId && it.isValid }
        if (displays.isEmpty()) return null

        if (preferredDisplayId >= 0) {
            displays.firstOrNull { it.displayId == preferredDisplayId }
                ?.takeIf { isStartAllowedOn(it.displayId, null) }
                ?.let { return it }
        }

        val lit = displays.filter { it.state != Display.STATE_OFF }
        lit.filter { it.displayId == 0 || hasPresentationFlag(it) }
            .minByOrNull { it.displayId }
            ?.takeIf { isStartAllowedOn(it.displayId, null) }
            ?.let { return it }

        lit.minByOrNull { it.displayId }
            ?.takeIf { isStartAllowedOn(it.displayId, null) }
            ?.let { return it }

        return displays.minByOrNull { it.displayId }
            ?.takeIf { isStartAllowedOn(it.displayId, null) }
    }

    /** API 29+ 的权威判断：能否在该屏上启动 Activity。 */
    private fun isStartAllowedOn(displayId: Int, intent: Intent?): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return true
        if (displayId == Display.DEFAULT_DISPLAY) return true
        val probe = intent ?: Intent(activity, SecondaryDisplayActivity::class.java)
        return try {
            val manager = activity.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                ?: return true
            manager.isActivityStartAllowedOnDisplay(activity, displayId, probe)
        } catch (error: Throwable) {
            // 查询失败不做否定判断，交给真正的 startActivity 裁决。
            Log.w(TAG, "查询 display=$displayId 启动权限失败", error)
            true
        }
    }

    private fun hasPresentationFlag(display: Display): Boolean =
        display.flags and Display.FLAG_PRESENTATION != 0

    private fun isPrivateFlag(display: Display): Boolean =
        display.flags and Display.FLAG_PRIVATE != 0

    private fun totalScreenCount(): Int {
        val mainId = mainDisplayId()
        val extra = runCatching {
            displayManager.displays.count { it.displayId != mainId && it.isValid }
        }.getOrDefault(0)
        return 1 + extra
    }

    // ------------------------------------------------------------------
    // 副屏引擎
    // ------------------------------------------------------------------

    private fun cachedEngine(): FlutterEngine? =
        FlutterEngineCache.getInstance().get(SECONDARY_ENGINE_ID)

    private fun isEngineDisplayingUi(): Boolean =
        runCatching { cachedEngine()?.renderer?.isDisplayingFlutterUi == true }.getOrDefault(false)

    /**
     * 取得（必要时创建）副屏引擎。
     *
     * 用 [FlutterEngineCache] 托管是关键：副屏 Activity 通过 `getCachedEngineId()`
     * 复用同一引擎，Activity 销毁时 Flutter 不会销毁引擎，从根本上消除
     * 「View 还挂着就 destroy」的原生崩溃。
     *
     * 走 cached engine 路径时 FlutterActivity 会跳过 `setupFlutterEngine()`，
     * 因此插件必须在此手动注册。
     */
    private fun ensureSecondaryEngine(): FlutterEngine? {
        cachedEngine()?.let { engine ->
            if (secondaryChannel == null) secondaryChannel = createSecondaryChannel(engine)
            return engine
        }
        return try {
            val loader = FlutterInjector.instance().flutterLoader()
            // 副屏引擎晚于主引擎创建，必须确保 loader 初始化完成，否则 native
            // 侧 attach 会直接崩溃。
            loader.startInitialization(activity.applicationContext)
            loader.ensureInitializationComplete(activity.applicationContext, null)
            // automaticallyRegisterPlugins=false，注册集中在本方法下半段，避免
            // 构造器自动注册 + 手动注册各跑一遍导致 isolate 起不来（窗口在、全黑）。
            // 不显式传 FlutterLoader / FlutterJNI：这两个参数在 Flutter 3.5x 起是
            // @NonNull，传 null 会编译失败；构造器内部会自己创建并初始化。
            val engine = FlutterEngine(activity.applicationContext, null, false)
            engineGeneration += 1
            clearStageTimestamps()
            record(Codes.STAGE, "创建副屏引擎 #$engineGeneration")
            try {
                GeneratedPluginRegistrant.registerWith(engine)
            } catch (error: Throwable) {
                Log.e(TAG, "副屏插件注册异常", error)
                record(Codes.STAGE, "插件注册异常 ${error.javaClass.simpleName}")
            }
            // 先挂通道、再启动 isolate：Dart 入口的**第一条**消息就是 `boot`，
            // 通道晚挂这条消息会丢，诊断就分不清「引擎没跑起来」和「跑起来了」。
            secondaryChannel = createSecondaryChannel(engine)
            val bundlePath = loader.findAppBundlePath()
            if (bundlePath == null) {
                record(Codes.ENGINE_CREATE, "findAppBundlePath() 返回 null")
                runCatching { engine.destroy() }
                return null
            }
            entrypointAt = now()
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(bundlePath, SECONDARY_ENTRYPOINT),
            )
            record(
                Codes.STAGE,
                "已请求执行 Dart 入口 $SECONDARY_ENTRYPOINT bundle=$bundlePath",
            )
            engine.renderer.addIsDisplayingFlutterUiListener(
                object : FlutterUiDisplayListener {
                    override fun onFlutterUiDisplayed() {
                        if (hostRef?.get() != null) markFrame()
                    }

                    override fun onFlutterUiNoLongerDisplayed() = Unit
                },
            )
            FlutterEngineCache.getInstance().put(SECONDARY_ENGINE_ID, engine)
            Log.i(TAG, "副屏引擎已创建")
            engine
        } catch (error: Throwable) {
            Log.e(TAG, "创建副屏引擎失败", error)
            lastSecondaryError = error.message
            setError(
                Codes.ENGINE_CREATE,
                "${error.javaClass.simpleName}: ${error.message}",
            )
            null
        }
    }

    private fun createSecondaryChannel(engine: FlutterEngine): MethodChannel {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, SECONDARY_CHANNEL)
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    // 副屏 Dart 入口开跑的第一条消息：证明 isolate 真的起来了。
                    "boot" -> {
                        bootAt = now()
                        record(Codes.STAGE, "副屏 Dart 入口已执行")
                        result.success(true)
                    }
                    // 副屏 isolate 挂好通道后主动报到，此时回放内容才不丢。
                    "ready" -> {
                        channelReadyAt = now()
                        record(Codes.STAGE, "副屏通道已就绪")
                        pushPayload(force = true)
                        lastMediaSound?.let { runCatching { channel.invokeMethod("mediaSound", it) } }
                        lastHostForeground?.let {
                            runCatching { channel.invokeMethod("hostForeground", it) }
                        }
                        if (hostRef?.get() != null) notifySecondaryReady()
                        result.success(true)
                    }
                    "requestUpdate" -> result.success(lastPayload)
                    "error" -> {
                        lastSecondaryError = call.arguments as? String
                        Log.e(TAG, "副屏引擎异常：$lastSecondaryError")
                        record(Codes.STAGE, "副屏 Dart 异常：$lastSecondaryError")
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Throwable) {
                Log.e(TAG, "副屏通道处理 ${call.method} 失败", error)
                result.error("secondary_error", error.message, null)
            }
        }
        return channel
    }

    /** 只在确认副屏 View 已 detach 后销毁引擎。 */
    private fun destroySecondaryEngine() {
        // 用户关掉 600ms 内又打开时，这里不能销毁刚被复用的引擎。
        if (enabled) return
        if (hostRef?.get() != null) {
            handler.postDelayed({ destroySecondaryEngine() }, ENGINE_DESTROY_DELAY_MS)
            return
        }
        tearDownSecondaryEngine("用户关闭双屏")
    }

    /** 真正销毁引擎，并清空阶段时间戳，保证下一次是干净的一轮诊断。 */
    private fun tearDownSecondaryEngine(reason: String) {
        secondaryChannel?.setMethodCallHandler(null)
        secondaryChannel = null
        val engine = cachedEngine()
        FlutterEngineCache.getInstance().remove(SECONDARY_ENGINE_ID)
        if (engine != null) {
            runCatching { engine.destroy() }
                .onSuccess { Log.i(TAG, "副屏引擎已销毁（$reason）") }
                .onFailure { Log.w(TAG, "销毁副屏引擎失败", it) }
        }
        clearStageTimestamps()
        engineBroken = false
        record(Codes.STAGE, "副屏引擎已销毁（$reason）")
    }

    /**
     * 引擎还能跑但永远不出首帧时，必须先把它丢掉。
     *
     * 旧逻辑会把这份坏引擎留在 [FlutterEngineCache] 里，下次开关复用的还是它，
     * 于是「怎么开都没画面」——这正是用户反复看到的失败。
     *
     * 销毁要等副屏 Activity 真正走完 onDestroy，否则 FlutterView 还挂在引擎上，
     * `destroy()` 会踩到已释放的 native 资源。
     */
    private fun recycleBrokenEngine() {
        if (engineBroken) return
        engineBroken = true
        record(Codes.ENGINE_RESET, "副屏长时间未出首帧，销毁引擎以便下次重建")
        // 置 dismissed 很关键：否则显示器事件会立刻触发 apply() 重新拉起，
        // 又用坏引擎跑一轮，形成「开关一次崩一次」的死循环。
        dismissed = true
        dismissHost(notify = false)
        var attempts = 0
        val recycle = object : Runnable {
            override fun run() {
                if (destroyed) return
                val last = lastHostRef?.get()
                val stillAlive = last != null && !last.isDestroyed
                if (stillAlive && attempts < 10) {
                    attempts += 1
                    handler.postDelayed(this, ENGINE_DESTROY_DELAY_MS)
                    return
                }
                tearDownSecondaryEngine("引擎未出首帧，自动回收")
            }
        }
        handler.postDelayed(recycle, ENGINE_DESTROY_DELAY_MS)
    }

    private fun forwardToSecondary(method: String, argument: Any?) {
        runCatching { secondaryChannel?.invokeMethod(method, argument) }
            .onFailure { Log.w(TAG, "同步副屏 $method 失败", it) }
    }

    private fun pushPayload(force: Boolean) {
        val channel = secondaryChannel ?: return
        val payload = lastPayload ?: return
        if (!force && payload == lastPushedPayload) return
        try {
            channel.invokeMethod("update", mapOf("payload" to payload))
            lastPushedPayload = payload
        } catch (error: Throwable) {
            // 副屏尚未就绪，ready 时会整份回放。
            lastPushedPayload = null
        }
    }

    private fun markFrame() {
        if (frameSeen) return
        frameSeen = true
        firstFrameAt = now()
        // 真的画出画面才算一次「健康启动」，自动重试计数清零。
        failStreak = 0
        Log.i(TAG, "副屏首帧已渲染")
        record(Codes.STAGE, "副屏首帧已渲染（入口后 ${elapsedSinceEntrypoint()}ms）")
        invokeMain("onSecondaryFrame", null)
    }

    // ------------------------------------------------------------------
    // 回传主屏 Dart
    // ------------------------------------------------------------------

    private fun notifySecondaryReady() = invokeMain("onSecondaryReady", null)

    private fun notifySecondaryHidden() = invokeMain("onSecondaryHidden", null)

    private fun notifySecondaryFrameMissing(code: String, message: String) {
        val detail = lastSecondaryError?.trim()
        val text = if (detail.isNullOrEmpty()) message else "$message\n副屏引擎异常：$detail"
        // 带上错误码，Dart 侧能直接展示、复制，便于定位。
        invokeMain(
            "onSecondaryFrameMissing",
            mapOf("code" to code, "message" to text),
        )
    }

    // ------------------------------------------------------------------
    // 诊断记录
    // ------------------------------------------------------------------

    private fun now(): Long = System.currentTimeMillis()

    private fun stamp(time: Long): String =
        if (time <= 0) "-" else timeFormat.format(Date(time))

    /** 入口执行后经过的毫秒数，用于判断「卡在哪一步、卡了多久」。 */
    private fun elapsedSinceEntrypoint(): Long =
        if (entrypointAt <= 0) 0 else (now() - entrypointAt).coerceAtLeast(0)

    private fun clearStageTimestamps() {
        entrypointAt = 0L
        bootAt = 0L
        channelReadyAt = 0L
        attachedAt = 0L
        firstFrameAt = 0L
    }

    private fun setError(code: String, detail: String) {
        errorCode = code
        errorDetail = detail
        record(code, detail)
    }

    /** 写一条诊断日志，同时打到 logcat（`adb logcat -s RetroEngineDual`）。 */
    private fun record(code: String, detail: String) {
        val line = "${stamp(now())} [$code] $detail"
        if (timeline.size >= TIMELINE_LIMIT) timeline.removeFirst()
        timeline.addLast(line)
        Log.i(TAG, "[$code] $detail")
    }

    private fun notifyDisplaysChanged() {
        val count = totalScreenCount()
        if (count == lastKnownCount) return
        lastKnownCount = count
        invokeMain("onDisplaysChanged", count)
    }

    private fun invokeMain(method: String, argument: Any?) {
        // 主引擎可能正在销毁，这里失败属正常情况。
        runCatching { mainChannel.invokeMethod(method, argument) }
    }

    // ------------------------------------------------------------------
    // 诊断信息
    // ------------------------------------------------------------------

    /**
     * 完整诊断快照，供设置页展示 / 复制。
     *
     * 关键是把「入口是否执行」「通道是否就绪」「有没有渲染」三件事分开看：
     * 只靠一句「副屏引擎启动异常」是没法定位的。
     */
    private fun diagnostics(): Map<String, Any?> {
        val engine = cachedEngine()
        val isolateExecuting = runCatching { engine?.dartExecutor?.isExecutingDart }.getOrNull()
        return mapOf(
            "errorCode" to errorCode,
            "errorDetail" to errorDetail,
            "lastEngineError" to lastSecondaryError,
            "engineGeneration" to engineGeneration,
            "engine" to mapOf(
                "cached" to (engine != null),
                "isolateExecuting" to isolateExecuting,
                "booted" to (bootAt > 0),
                "channelReady" to (channelReadyAt > 0),
                "displayingUi" to isEngineDisplayingUi(),
                "firstFrame" to (firstFrameAt > 0),
                "broken" to engineBroken,
            ),
            "stage" to mapOf(
                "entrypointAt" to stamp(entrypointAt),
                "bootAt" to stamp(bootAt),
                "channelReadyAt" to stamp(channelReadyAt),
                "attachedAt" to stamp(attachedAt),
                "firstFrameAt" to stamp(firstFrameAt),
                "bootAfterMs" to delta(bootAt),
                "readyAfterMs" to delta(channelReadyAt),
                "frameAfterMs" to delta(firstFrameAt),
            ),
            "host" to mapOf(
                "enabled" to enabled,
                "attached" to attached,
                "launching" to launching,
                "dismissed" to dismissed,
                "suspended" to suspended,
                "frameSeen" to frameSeen,
                "failStreak" to failStreak,
                "targetDisplayId" to targetDisplayId,
                "preferredDisplayId" to preferredDisplayId,
                "mainDisplayId" to mainDisplayId(),
                "screenCount" to totalScreenCount(),
            ),
            "device" to mapOf(
                "brand" to Build.BRAND,
                "manufacturer" to Build.MANUFACTURER,
                "model" to Build.MODEL,
                "android" to Build.VERSION.RELEASE,
                "sdk" to Build.VERSION.SDK_INT,
            ),
            "displays" to allDisplayInfo(),
            "timeline" to timeline.toList(),
        )
    }

    /** 相对「请求执行入口」的耗时，-1 表示该阶段未到达。 */
    private fun delta(at: Long): Long =
        if (at <= 0 || entrypointAt <= 0) -1L else (at - entrypointAt).coerceAtLeast(0L)

    private fun showResult(
        ok: Boolean,
        reason: String,
        message: String,
        display: Display?,
    ): Map<String, Any?> = mapOf(
        "ok" to ok,
        "reason" to reason,
        "message" to message,
        "errorCode" to errorCode,
        "displayId" to (display?.displayId ?: -1),
        "displayName" to (display?.name ?: ""),
        "displayOff" to (display != null && display.state == Display.STATE_OFF),
        "count" to totalScreenCount(),
        "displays" to allDisplayInfo(),
    )

    private fun allDisplayInfo(): List<Map<String, Any?>> {
        val mainId = mainDisplayId()
        val list = ArrayList<Map<String, Any?>>()
        val displays = runCatching { displayManager.displays }.getOrElse { emptyArray() }
        for (display in displays) {
            runCatching { describe(display, mainId) }.getOrNull()?.let(list::add)
        }
        if (list.isEmpty()) {
            displayManager.getDisplay(Display.DEFAULT_DISPLAY)?.let {
                runCatching { describe(it, mainId) }.getOrNull()?.let(list::add)
            }
        }
        return list.sortedBy { (it["id"] as? Int) ?: 0 }
    }

    @Suppress("DEPRECATION")
    private fun describe(display: Display, mainId: Int): Map<String, Any?> {
        val metrics = DisplayMetrics()
        display.getMetrics(metrics)
        val presentation = hasPresentationFlag(display)
        val private = isPrivateFlag(display)
        val isMain = display.displayId == mainId
        return mapOf(
            "id" to display.displayId,
            "name" to display.name,
            "presentation" to presentation,
            "private" to private,
            "mirror" to (private && !presentation),
            "usable" to !private,
            "candidate" to !isMain,
            "rank" to when {
                isMain -> -1
                display.displayId == preferredDisplayId -> 0
                presentation && !private -> 1
                !private -> 2
                else -> 3
            },
            "state" to display.state,
            "width" to metrics.widthPixels,
            "height" to metrics.heightPixels,
            "density" to metrics.density,
            "rotation" to display.rotation,
        )
    }
}