package com.remotedesk.host

import android.app.Activity
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import java.io.File

/**
 * Phase 1: settings screen skeleton. It also shows the box's details,
 * which decide how the Phase 7 host gets built (Android version, root, ADB).
 */
class MainActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val pad = (24 * resources.displayMetrics.density).toInt()
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(pad, pad, pad, pad)
        }

        layout.addView(TextView(this).apply {
            text = "Remote Desk Host 0.1.0"
            textSize = 24f
        })

        layout.addView(TextView(this).apply {
            text = "\nHosting arrives in Phase 7. Screenshot this screen and send it over:\n"
            textSize = 16f
        })

        layout.addView(TextView(this).apply {
            text = deviceReport()
            textSize = 16f
        })

        setContentView(layout)
    }

    private fun deviceReport(): String {
        val adbOn = Settings.Global.getInt(contentResolver, Settings.Global.ADB_ENABLED, 0) == 1
        return buildString {
            appendLine("Model: ${Build.MANUFACTURER} ${Build.MODEL}")
            appendLine("Android: ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})")
            appendLine("CPU: ${Build.SUPPORTED_ABIS.joinToString()}")
            appendLine("Rooted: ${if (looksRooted()) "probably yes" else "no"}")
            appendLine("USB/ADB debugging: ${if (adbOn) "on" else "off"}")
        }
    }

    private fun looksRooted(): Boolean =
        listOf("/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su", "/data/adb/magisk")
            .any { File(it).exists() }
}
