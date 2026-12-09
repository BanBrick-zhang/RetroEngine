package com.retroengine.app

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

/**
 * 把「轴」形式的方向输入翻译成导航事件交给 Flutter。
 *
 * 为什么需要它：Android 只会把十字键的 [KeyEvent] 交给 Flutter 引擎，而不少
 * 手柄（XInput / DInput 模式、部分掌机内置手柄）把十字键报成
 * `AXIS_HAT_X` / `AXIS_HAT_Y`，个别廉价手柄干脆混在左摇杆
 * `AXIS_X` / `AXIS_Y` 上。这类输入只产生 [MotionEvent]，Flutter 引擎默认
 * 不处理 MotionEvent，最终表现就是「A / B / X / Y 全都能用，四个方向键
 * 一点反应都没有」。
 *
 * 这里做四件事：
 * 1. hat 轴优先，没有 hat 再退回左摇杆，按死区判方向；
 * 2. 边沿触发：轴回中之后同一方向才会再次上报，等价于实体方向键的
 *    「按下 → 松开」；
 * 3. 按住不放先在 [REPEAT_DELAY_MS] 后开始、之后每 [REPEAT_INTERVAL_MS]
 *    连发一次，手感对齐系统给实体方向键的连发；
 * 4. 如果这只手柄同时还在发 `KEYCODE_DPAD_*` 按键，轴这一路就不出声，
 *    免得一次操作让焦点走两格。
 */
class GamepadAxisBridge(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val handler = Handler(Looper.getMainLooper())

    /** 当前按住的方向，null 表示轴已回中。 */
    private var direction: String? = null

    /** 最近一次收到实体方向键的时间：这类手柄的轴读数只是按键的「影子」。 */
    private var lastDpadKeyAt = 0L

    /** 最近一次真正上报轴方向的时间：反过来给「轴先到」的手柄让按键让路。 */
    private var lastAxisAt = 0L

    private val repeat = object : Runnable {
        override fun run() {
            val current = direction ?: return
            emit(current)
            handler.postDelayed(this, REPEAT_INTERVAL_MS)
        }
    }

    /**
     * 记录按键形式的方向键。
     *
     * 两个方向都要让路：
     * - 按键先到 → [handleMotionEvent] 看 [lastDpadKeyAt] 不再上报轴；
     * - 轴先到 → 这里返回 true，调用方直接吞掉这条按键。
     *
     * 少了后半段，一次按键会「轴报一次 + 键报一次」，焦点一跳两格
     * （主界面网格、选项菜单里表现为「按一下跳过两个栏目」）。
     *
     * @return true 表示这条按键只是刚才轴事件的影子，应当丢弃。
     */
    fun noteKeyEvent(keyCode: Int): Boolean {
        if (!isDpadKey(keyCode)) return false
        val now = SystemClock.uptimeMillis()
        val shadow = now - lastAxisAt < AXIS_SUPPRESS_MS
        lastDpadKeyAt = now
        return shadow
    }

    /**
     * 处理一次 generic motion 事件。
     *
     * @return 是否由这里处理掉；返回 false 表示继续交给系统 / Flutter 引擎。
     */
    fun handleMotionEvent(event: MotionEvent): Boolean {
        // 只关心手柄（摇杆 / 体感以外的轴），鼠标悬停之类的照旧走原路径。
        if (event.source and InputDevice.SOURCE_CLASS_JOYSTICK == 0) return false
        val next = readDirection(event)
        if (next == direction) return false
        direction = next
        handler.removeCallbacks(repeat)
        if (next == null) return false
        // 同一次操作已经被按键那条路报过（Flutter 能收到 KeyEvent），轴这边不重复发。
        if (SystemClock.uptimeMillis() - lastDpadKeyAt < KEY_SUPPRESS_MS) return false
        emit(next)
        handler.postDelayed(repeat, REPEAT_DELAY_MS)
        return true
    }

    fun dispose() {
        handler.removeCallbacks(repeat)
    }

    private fun readDirection(event: MotionEvent): String? {
        val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
        val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
        if (abs(hatX) >= HAT_DEADZONE || abs(hatY) >= HAT_DEADZONE) {
            return if (abs(hatY) >= abs(hatX)) {
                if (hatY > 0f) DOWN else UP
            } else {
                if (hatX > 0f) RIGHT else LEFT
            }
        }
        // 没有 hat 轴的手柄：把左摇杆当方向输入，死区放大避免误触。
        val x = event.getAxisValue(MotionEvent.AXIS_X)
        val y = event.getAxisValue(MotionEvent.AXIS_Y)
        if (abs(x) >= STICK_DEADZONE || abs(y) >= STICK_DEADZONE) {
            return if (abs(y) >= abs(x)) {
                if (y > 0f) DOWN else UP
            } else {
                if (x > 0f) RIGHT else LEFT
            }
        }
        return null
    }

    private fun emit(direction: String) {
        lastAxisAt = SystemClock.uptimeMillis()
        channel.invokeMethod("direction", direction)
    }

    private fun isDpadKey(keyCode: Int): Boolean = when (keyCode) {
        KeyEvent.KEYCODE_DPAD_UP,
        KeyEvent.KEYCODE_DPAD_DOWN,
        KeyEvent.KEYCODE_DPAD_LEFT,
        KeyEvent.KEYCODE_DPAD_RIGHT -> true
        else -> false
    }

    private companion object {
        const val CHANNEL = "retroengine/gamepad_axis"
        const val UP = "up"
        const val DOWN = "down"
        const val LEFT = "left"
        const val RIGHT = "right"

        /** hat 轴是 ±1 的开关量，留一点余量即可。 */
        const val HAT_DEADZONE = 0.5f

        /** 摇杆死区：太小会被摇杆回弹误触。 */
        const val STICK_DEADZONE = 0.6f

        const val REPEAT_DELAY_MS = 380L
        const val REPEAT_INTERVAL_MS = 90L

        /** 按键与轴同时存在时，以按键为准的时间窗。 */
        const val KEY_SUPPRESS_MS = 300L

        /** 轴先到时，紧随其后的方向键按键视为影子、直接丢弃的时间窗。 */
        const val AXIS_SUPPRESS_MS = 120L
    }
}