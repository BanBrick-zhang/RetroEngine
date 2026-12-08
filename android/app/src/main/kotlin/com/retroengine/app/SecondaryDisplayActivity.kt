package com.retroengine.app

import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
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
        // 副屏只负责展示，但窗口本身必须「可聚焦」。
        //
        // 双屏掌机（RP Duo、AYN Thor 等）是按「屏幕」投递按键的：拉起副屏后
        // 系统把聚焦屏幕整体切到副屏。如果副屏窗口标了 FLAG_NOT_FOCUSABLE，
        // 这块屏幕上就没有任何窗口能接收按键 —— 手柄事件既回不到主屏，也不会
        // 被消费，只能一直压在输入队列里。表现正是：按手柄毫无反应，点一下
        // 主屏（聚焦屏幕切回主屏）才恢复；压久了系统还会判定「输入分发超时」
        // 弹出应用无响应（ANR）。
        //
        // 所以这里不给副屏加 NOT_FOCUSABLE：让按键有确定的落点，再由
        // dispatchKeyEvent 原样转投给主屏。触摸事件不受影响：触摸按屏幕坐标
        // 投递，点主屏仍然由主屏窗口处理。
        window.clearFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // 副屏不承载输入法，拿到焦点时也不要弹键盘。
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            window.decorView.defaultFocusHighlightEnabled = false
        }
        bridge.onSecondaryAttached(this)
    }

    override fun onDestroy() {
        val configChange = isChangingConfigurations
        if (accepted) bridge?.onSecondaryDetached(this, configChange)
        accepted = false
        bridge = null
        super.onDestroy()
    }

    /**
     * 副屏只负责展示，绝不消费手柄按键：一律转投给主屏。
     *
     * 双屏掌机会把手柄事件投给「聚焦屏幕上的聚焦窗口」。把副屏窗口做成可聚焦
     * （见 onCreate 的说明）之后，按键有了确定性落点，但落点在副屏上；这里
     * 把它原样塞回主屏的 FlutterView，主引擎的按键管线照常工作，同时顺手把
     * 焦点请求交还主屏。无论主屏是否消费，副屏都必须返回 true —— 否则这次
     * 按键会被当成「没人处理」，事件又会卡回系统队列。
     *
     * 触摸事件不经过这里（走 onTouchEvent），点主屏仍然由主屏处理。
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (!isGamepadKey(event.keyCode)) return super.dispatchKeyEvent(event)
        // 桥接已释放（退出中 / 主屏已销毁）：不要再吞按键，交回系统。
        val bridge = bridge ?: return super.dispatchKeyEvent(event)
        // 先转投给主屏视图树（主引擎照常处理），再把焦点请求还给主屏。
        bridge.deliverKeyToMain(KeyEvent(event))
        bridge.focusMainWindow()
        // 副屏不再响应：它只负责展示。
        return true
    }

    /** 手柄 / 摇杆 / 手柄上的方向键：这些一律属于主屏。 */
    private fun isGamepadKey(keyCode: Int): Boolean = when (keyCode) {
        KeyEvent.KEYCODE_DPAD_UP,
        KeyEvent.KEYCODE_DPAD_DOWN,
        KeyEvent.KEYCODE_DPAD_LEFT,
        KeyEvent.KEYCODE_DPAD_RIGHT,
        KeyEvent.KEYCODE_DPAD_CENTER,
        KeyEvent.KEYCODE_BUTTON_A,
        KeyEvent.KEYCODE_BUTTON_B,
        KeyEvent.KEYCODE_BUTTON_X,
        KeyEvent.KEYCODE_BUTTON_Y,
        KeyEvent.KEYCODE_BUTTON_L1,
        KeyEvent.KEYCODE_BUTTON_R1,
        KeyEvent.KEYCODE_BUTTON_L2,
        KeyEvent.KEYCODE_BUTTON_R2,
        KeyEvent.KEYCODE_BUTTON_SELECT,
        KeyEvent.KEYCODE_BUTTON_START,
        KeyEvent.KEYCODE_BUTTON_MODE,
        KeyEvent.KEYCODE_ENTER,
        KeyEvent.KEYCODE_ESCAPE,
        KeyEvent.KEYCODE_BACK -> true

        else -> false
    }

    /**
     * 摇杆 / hat 轴事件同样只属于主屏。
     *
     * 这类输入不会产生 KeyEvent：不少手柄把十字键报成 `AXIS_HAT_X/Y`，个别
     * 廉价手柄直接混在左摇杆上。只把焦点还给主屏是不够的 —— 事件本身已经被
     * 系统投递到副屏，主屏根本收不到，表现为「A / B 能用，方向键毫无反应」。
     * 所以这里先原样转投回主屏的轴桥接，再把焦点还回去。
     */
    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.isFromSource(InputDevice.SOURCE_JOYSTICK) ||
            event.isFromSource(InputDevice.SOURCE_GAMEPAD)
        ) {
            val bridge = bridge ?: return super.dispatchGenericMotionEvent(event)
            bridge.deliverMotionToMain(event)
            bridge.focusMainWindow()
            return true
        }
        return super.dispatchGenericMotionEvent(event)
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