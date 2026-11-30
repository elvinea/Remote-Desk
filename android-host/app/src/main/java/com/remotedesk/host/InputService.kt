package com.remotedesk.host

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.hypot

/**
 * Turns the phone's input into taps, swipes and system actions on the box.
 * Android only lets an app do this through an accessibility service that the user turns on.
 *
 * What works: pointer (with an on-screen cursor), click = tap, right click = long press,
 * drag = swipe, scroll = swipe, Esc = Back, Win/Home = Home, Menu = Recents,
 * typing into text fields, Backspace, Enter, media and volume keys.
 * Not possible without root: arbitrary key presses (e.g. arrow keys into games).
 */
class InputService : AccessibilityService() {
    companion object {
        @Volatile var instance: InputService? = null
            private set
    }

    private val main = Handler(Looper.getMainLooper())
    private var cursor: CursorView? = null
    private var cursorParams: WindowManager.LayoutParams? = null
    private var x = 0f
    private var y = 0f
    private var screenW = 1
    private var screenH = 1

    private var leftDownAt = 0L
    private var leftDownX = 0f
    private var leftDownY = 0f
    private var leftHeld = false
    private var pendingScroll = 0f
    private var scrollScheduled = false

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        val (w, h) = realScreenSize(this)
        screenW = w
        screenH = h
        x = w / 2f
        y = h / 2f
        addCursor()
        AdbBridge.reconnectIfSetUp(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    override fun onDestroy() {
        instance = null
        removeCursor()
        super.onDestroy()
    }

    /** Input frame from the phone (any thread). */
    fun handle(body: ByteArray) {
        if (body.isEmpty()) return
        val b = ByteBuffer.wrap(body).order(ByteOrder.LITTLE_ENDIAN)
        val type = b.get().toInt() and 0xFF
        main.post {
            try {
                when (type) {
                    0x01 -> if (body.size >= 4) key(b.getShort(1).toInt() and 0xFFFF, body[3].toInt() != 0)
                    0x02 -> if (body.size >= 5) moveBy(b.getShort(1).toFloat(), b.getShort(3).toFloat())
                    0x03 -> if (body.size >= 5) moveTo((b.getShort(1).toInt() and 0xFFFF) / 65535f * screenW,
                                                       (b.getShort(3).toInt() and 0xFFFF) / 65535f * screenH)
                    0x04 -> if (body.size >= 3) button(body[1].toInt(), body[2].toInt() != 0)
                    0x05 -> if (body.size >= 5) scroll(b.getShort(3).toFloat())
                    0x06 -> typeText(String(body, 1, body.size - 1, Charsets.UTF_8))
                    // 0x07 controller: no virtual gamepad on Android without root.
                }
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Input failed: $e")
            }
        }
    }

    fun releaseAll() {
        main.post { leftHeld = false }
    }

    // MARK: pointer

    private fun moveBy(dx: Float, dy: Float) = moveTo(x + dx, y + dy)

    private fun moveTo(nx: Float, ny: Float) {
        x = nx.coerceIn(0f, screenW - 1f)
        y = ny.coerceIn(0f, screenH - 1f)
        showCursor()
    }

    private fun button(button: Int, down: Boolean) {
        when (button) {
            0 -> if (down) {
                leftHeld = true
                leftDownAt = SystemClock.uptimeMillis()
                leftDownX = x
                leftDownY = y
            } else if (leftHeld) {
                leftHeld = false
                val held = SystemClock.uptimeMillis() - leftDownAt
                if (hypot(x - leftDownX, y - leftDownY) < 12) {
                    tap(x, y, if (held > 500) 600L else 40L)           // click (or long press if held)
                } else {
                    swipe(leftDownX, leftDownY, x, y, held.coerceIn(100L, 1500L)) // drag
                }
            }
            1 -> if (!down) tap(x, y, 600L)                             // right click = long press
        }
    }

    private fun scroll(dy: Float) {
        // Batch wheel events into one swipe every ~120 ms.
        pendingScroll += dy
        if (scrollScheduled) return
        scrollScheduled = true
        main.postDelayed({
            scrollScheduled = false
            val amount = pendingScroll / 120f * (screenH / 8f) // one notch ≈ 1/8 screen
            pendingScroll = 0f
            if (amount != 0f) {
                val endY = (y + amount).coerceIn(1f, screenH - 2f)
                swipe(x, y, x, endY, 150L)
            }
        }, 120)
    }

    private fun tap(px: Float, py: Float, durationMs: Long) {
        val path = Path().apply { moveTo(px, py) }
        dispatch(GestureDescription.StrokeDescription(path, 0, durationMs))
    }

    private fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long) {
        val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        dispatch(GestureDescription.StrokeDescription(path, 0, durationMs))
    }

    private fun dispatch(stroke: GestureDescription.StrokeDescription) {
        // Hide the cursor during the gesture so it isn't what gets tapped.
        cursor?.visibility = View.INVISIBLE
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) { showCursor() }
            override fun onCancelled(gestureDescription: GestureDescription?) { showCursor() }
        }, main)
    }

    // MARK: keys

    private fun key(vk: Int, down: Boolean) {
        if (!down) return
        // With ADB set up, send real key presses (arrows, Enter, letters… all work).
        if (AdbBridge.connected) {
            val code = AdbBridge.androidKeyCode(vk)
            if (code != null) {
                AdbBridge.keyEvent(code)
                return
            }
        }
        when (vk) {
            0x1B, 0xA6 -> performGlobalAction(GLOBAL_ACTION_BACK)           // Esc, Back
            0xAC -> performGlobalAction(GLOBAL_ACTION_HOME)                 // Home (TV)
            0x29 -> tap(x, y, 40L)                                          // OK without ADB: tap at the cursor
            0x5B, 0x5C, 0x24 -> performGlobalAction(GLOBAL_ACTION_HOME)     // Win, Home
            0x5D -> performGlobalAction(GLOBAL_ACTION_RECENTS)             // Menu
            0x08 -> backspace()
            0x0D -> enter()
            0xB3 -> mediaKey(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            0xB0 -> mediaKey(KeyEvent.KEYCODE_MEDIA_NEXT)
            0xB1 -> mediaKey(KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            0xAF -> volume(AudioManager.ADJUST_RAISE)
            0xAE -> volume(AudioManager.ADJUST_LOWER)
            0xAD -> volume(AudioManager.ADJUST_TOGGLE_MUTE)
            else -> {
                // Letters/digits typed from overlays: put them in the focused text field.
                val ch = printable(vk)
                if (ch != null) typeText(ch)
            }
        }
    }

    private fun printable(vk: Int): String? = when (vk) {
        in 0x41..0x5A -> (vk + 32).toChar().toString()
        in 0x30..0x39 -> vk.toChar().toString()
        0x20 -> " "
        else -> null
    }

    private fun mediaKey(code: Int) {
        val am = getSystemService(AudioManager::class.java)
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
    }

    private fun volume(direction: Int) {
        getSystemService(AudioManager::class.java)
            .adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI)
    }

    private fun focusedField(): AccessibilityNodeInfo? =
        rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }

    private fun typeText(text: String) {
        val node = focusedField() ?: run {
            if (AdbBridge.connected) AdbBridge.text(text)
            return
        }
        val current = node.text?.toString().orEmpty().takeUnless { node.isShowingHintText } ?: ""
        setText(node, current + text)
    }

    private fun backspace() {
        val node = focusedField() ?: return
        val current = node.text?.toString().orEmpty().takeUnless { node.isShowingHintText } ?: ""
        if (current.isNotEmpty()) setText(node, current.dropLast(1))
    }

    private fun setText(node: AccessibilityNodeInfo, text: String) {
        node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        })
    }

    private fun enter() {
        val node = focusedField()
        if (node != null && Build.VERSION.SDK_INT >= 30) {
            node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
        }
    }

    // MARK: cursor overlay

    private val hideCursor = Runnable { cursor?.visibility = View.INVISIBLE }

    private fun addCursor() {
        val view = CursorView(this)
        val params = WindowManager.LayoutParams(
            48, 48,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply { gravity = Gravity.TOP or Gravity.START }
        view.visibility = View.INVISIBLE
        getSystemService(WindowManager::class.java).addView(view, params)
        cursor = view
        cursorParams = params
    }

    private fun showCursor() {
        val view = cursor ?: return
        val params = cursorParams ?: return
        params.x = x.toInt()
        params.y = y.toInt()
        try { getSystemService(WindowManager::class.java).updateViewLayout(view, params) } catch (_: Exception) {}
        view.visibility = View.VISIBLE
        main.removeCallbacks(hideCursor)
        main.postDelayed(hideCursor, 4000)
    }

    private fun removeCursor() {
        cursor?.let { try { getSystemService(WindowManager::class.java).removeView(it) } catch (_: Exception) {} }
        cursor = null
    }

    /** A simple arrow pointer, tip at the top-left corner. */
    private class CursorView(context: Context) : View(context) {
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; style = Paint.Style.FILL }
        private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK; style = Paint.Style.STROKE; strokeWidth = 3f }
        private val arrow = Path().apply {
            moveTo(2f, 2f); lineTo(2f, 38f); lineTo(12f, 29f); lineTo(19f, 44f)
            lineTo(26f, 41f); lineTo(19f, 26f); lineTo(32f, 26f); close()
        }
        override fun onDraw(canvas: Canvas) {
            canvas.drawPath(arrow, fill)
            canvas.drawPath(arrow, edge)
        }
    }
}
