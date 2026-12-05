package com.retroengine.app

import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngineCache

/**
 * 副屏（下屏）承载界面，对应 SaveDeck 的 `CompanionActivity`。
 *
 * 关键点：
 *
 * 1. **所有校验都在 `super.onCreate()` 之前完成**。FlutterActivity 走 cached
 *    engine 路径时，若缓存里没有对应引擎会直接抛 `IllegalStateException`。
 *    进程被系统回收后重建本 Activity 时缓存必然是空的 —— 旧实现正是在这里
 *    `super.onCreate()` 抛异常导致整个 App 闪退。
 * 2. **令牌不符立即自毁**，不向桥接回报任何东西，避免旧实例顶掉新实例。
 * 3. **引擎归桥接管**，本 Activity 销毁时不会销毁引擎，杜绝「View 还挂着
 *    就 destroy」的原生崩溃。
 */
class SecondaryDisplayActivity : FlutterActivity() {

    companion object {
        private const val TAG = "SecondaryDisplay"

        /** 期望落在哪块屏幕上（-1 表示不校验）。 */
        const val EXTRA_DISPLAY_ID = "com.retroengine.app.extra.DISPLAY_ID"

        /** 本次启动的会话令牌。 */
        const val EXTRA_SESSION = "com.retroengine.app.extra.SESSION"
    }

    private var bridge: DualScreenBridge? = null
    private var accepted = false

    /** 复用桥接创建并缓存好的副屏引擎。 */
    override fun getCachedEngineId(): String = DualScreenBridge.SECONDARY_ENGINE_ID

    /** 引擎的生命周期归桥接管，本 Activity 销毁时不得销毁它。 */
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        val bridge = DualScreenBridge.bridge()
        val session = intent.getStringExtra(EXTRA_SESSION)
        val expectedDisplayId = intent.getIntExtra(EXTRA_DISPLAY_ID, -1)
        val actualDisplayId = currentDisplayId()

        // 1) 没有桥接 / 缓存引擎：这是进程被杀后系统恢复出来的「僵尸实例」。
        //    绝不能进入 super.onCreate()，否则 FlutterActivity 会抛
        //    IllegalStateException("cached FlutterEngine did not exist") 而闪退。
        if (bridge == null || !FlutterEngineCache.getInstance()
                .contains(DualScreenBridge.SECONDARY_ENGINE_ID)
        ) {
            Log.w(TAG, "无有效会话上下文（进程重建？），副屏退出")
            closeSelf()
            return
        }

        // 2) 系统没把界面放到副屏上（多为该屏不允许启动 Activity）。
        if (expectedDisplayId >= 0 && actualDisplayId != expectedDisplayId) {
            Log.w(TAG, "屏幕不符 expected=$expectedDisplayId actual=$actualDisplayId，退出")
            bridge.onSecondaryRejectedOnDisplay(actualDisplayId, expectedDisplayId)
            closeSelf()
            return
        }

        // 3) 令牌过期：迟到的 / 重放的启动，绝不能接管当前副屏。
        if (!bridge.accepts(session)) {
            Log.w(TAG, "会话已失效 session=$session，退出")
            closeSelf()
            return
        }

        super.onCreate(savedInstanceState)
        this.bridge = bridge
        accepted = true
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        bridge.onSecondaryAttached(this)
    }

    override fun onDestroy() {
        val configChange = isChangingConfigurations
        if (accepted) bridge?.onSecondaryDetached(this, configChange)
        accepted = false
        bridge = null
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun currentDisplayId(): Int = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.displayId ?: -1
        } else {
            windowManager.defaultDisplay.displayId
        }
    } catch (error: Exception) {
        Log.w(TAG, "读取当前显示器失败", error)
        -1
    }

    internal fun finishAndRemoveTaskCompat() {
        runCatching { finishAndRemoveTask() }
            .onFailure {
                Log.w(TAG, "finishAndRemoveTask 失败，退回 finish()", it)
                finish()
            }
    }

    private fun closeSelf() {
        if (isFinishing) return
        finishAndRemoveTaskCompat()
    }
}