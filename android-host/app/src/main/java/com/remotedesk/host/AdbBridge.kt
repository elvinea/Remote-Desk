package com.remotedesk.host

import android.content.ComponentName
import android.content.Context
import android.util.Log
import dadb.AdbKeyPair
import dadb.AdbShellStream
import dadb.Dadb
import java.io.File
import java.util.concurrent.Executors

/**
 * Talks to the box's own debugging service (ADB over the network, 127.0.0.1:5555)
 * so the app can do what normally needs a PC:
 *  - switch on the accessibility service (control) without the Settings dialog
 *  - send real key presses (arrows, Enter, Back, letters…) which apps can't do otherwise
 *
 * Needs "USB debugging" / "ADB over network" on in Developer options, and a one-time
 * "Allow debugging?" approval on the box.
 */
object AdbBridge {
    private const val PREFS = "adb"
    private const val KEY_ENABLED = "enabled"

    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var dadb: Dadb? = null
    @Volatile private var shell: AdbShellStream? = null

    val connected: Boolean get() = dadb != null

    fun wasSetUp(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_ENABLED, false)

    private fun keyPair(context: Context): AdbKeyPair {
        val priv = File(context.filesDir, "adbkey")
        val pub = File(context.filesDir, "adbkey.pub")
        if (!priv.exists() || !pub.exists()) AdbKeyPair.generate(priv, pub)
        return AdbKeyPair.read(priv, pub)
    }

    /**
     * Connects (the box shows "Allow debugging?" the first time) and turns control on.
     * Runs in the background; [done] gets null on success or an error message.
     */
    fun setUp(context: Context, done: (String?) -> Unit) {
        val app = context.applicationContext
        worker.execute {
            val error = try {
                val d = connectBlocking(app)
                enableAccessibility(app, d)
                app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_ENABLED, true).apply()
                null
            } catch (e: Exception) {
                Log.w(TAG, "ADB setup failed", e)
                "Couldn't reach this box's debugging service (${e.javaClass.simpleName}).\n\n" +
                    "Check Developer options: turn on USB debugging, and ADB / Network debugging if the box has it. " +
                    "Then try again and choose Allow (tick Always allow) when the box asks."
            }
            done(error)
        }
    }

    /** Quietly reconnects at start-up if it was set up before (no prompt once approved). */
    fun reconnectIfSetUp(context: Context) {
        if (!wasSetUp(context) || connected) return
        val app = context.applicationContext
        worker.execute {
            try {
                connectBlocking(app)
                Log.i(TAG, "ADB reconnected")
            } catch (e: Exception) {
                Log.i(TAG, "ADB not available: $e")
            }
        }
    }

    private fun connectBlocking(context: Context): Dadb {
        dadb?.let { return it }
        val d = Dadb.create("127.0.0.1", 5555, keyPair(context))
        d.shell("echo ok") // forces authentication; throws if refused
        dadb = d
        return d
    }

    private fun enableAccessibility(context: Context, d: Dadb) {
        val me = ComponentName(context, InputService::class.java).flattenToString()
        val current = d.shell("settings get secure enabled_accessibility_services").output.trim()
        val list = current.split(':').filter { it.isNotBlank() && it != "null" }.toMutableList()
        if (list.none { it.equals(me, ignoreCase = true) }) list += me
        d.shell("settings put secure enabled_accessibility_services ${list.joinToString(":")}")
        d.shell("settings put secure accessibility_enabled 1")
    }

    /** Sends one key press (Android key code). Fire-and-forget. */
    /**
     * Test: takes a screenshot through ADB (as the box's shell, not as an app) and copies it
     * into [dst]. Shows whether the shell can see video that normal screen capture can't.
     */
    fun captureTest(context: Context, dst: java.io.File): String? = try {
        val d = dadb ?: if (wasSetUp(context)) connectBlocking(context.applicationContext) else return "Set up full control (ADB) first."
        val remote = "/data/local/tmp/remotedesk_test.png"
        d.shell("screencap -p $remote")
        d.pull(dst, remote)
        d.shell("rm -f $remote")
        null
    } catch (e: Exception) {
        Log.w(TAG, "Capture test failed: $e")
        dadb = null
        e.message ?: "Capture test failed."
    }

    fun keyEvent(code: Int) = run("input keyevent $code")

    /** Types text (for when no text field is focused for the accessibility route). */
    fun text(text: String) {
        val escaped = text.replace("\\", "\\\\").replace("'", "'\\''").replace(" ", "%s")
        run("input text '$escaped'")
    }

    private fun run(command: String) {
        val d = dadb ?: return
        worker.execute {
            try {
                // A long-lived shell avoids opening a new ADB stream for every key.
                val s = shell ?: d.openShell().also { shell = it }
                s.write("$command\n")
            } catch (e: Exception) {
                Log.w(TAG, "ADB command failed: $e")
                try { shell?.close() } catch (_: Exception) {}
                shell = null
            }
        }
    }

    /** Windows virtual-key → Android key code (null = not mapped). */
    fun androidKeyCode(vk: Int): Int? = when (vk) {
        in 0x41..0x5A -> 29 + (vk - 0x41)       // A–Z
        in 0x30..0x39 -> 7 + (vk - 0x30)        // 0–9
        in 0x70..0x7B -> 131 + (vk - 0x70)      // F1–F12
        in 0x60..0x69 -> 144 + (vk - 0x60)      // numpad 0–9
        0x26 -> 19; 0x28 -> 20; 0x25 -> 21; 0x27 -> 22 // arrows → D-pad
        0x29 -> 23      // Select → D-pad centre (OK)
        0xA6 -> 4       // Browser Back → Back
        0xAC -> 3       // Browser Home → Home
        0x0D -> 66      // Enter
        0x20 -> 62      // Space
        0x08 -> 67      // Backspace
        0x2E -> 112     // Delete
        0x09 -> 61      // Tab
        0x1B -> 4       // Esc → Back
        0x5B, 0x5C -> 3 // Win → Home
        0x24 -> 122     // Home (cursor)
        0x23 -> 123     // End
        0x21 -> 92      // Page Up
        0x22 -> 93      // Page Down
        0x5D -> 82      // Menu
        0xBD -> 69; 0xBB -> 70; 0xDB -> 71; 0xDD -> 72; 0xBA -> 74; 0xBC -> 55; 0xBE -> 56; 0xBF -> 76 // - = [ ] ; , . /
        0xB3 -> 85; 0xB0 -> 87; 0xB1 -> 88   // play/pause, next, previous
        0xAF -> 24; 0xAE -> 25; 0xAD -> 164  // volume up, down, mute
        else -> null
    }
}
