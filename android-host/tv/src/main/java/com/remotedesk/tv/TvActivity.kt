package com.remotedesk.tv

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Settings for the TV helper: provider login and the VPN route check. */
class TvActivity : Activity() {
    private lateinit var status: TextView
    private lateinit var loginButton: Button
    private lateinit var checkButton: Button
    private val handler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pad = (24 * resources.displayMetrics.density).toInt()
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(pad, pad, pad, pad)
        }
        layout.addView(TextView(this).apply { text = "Remote Desk TV 0.1.4"; textSize = 24f })
        layout.addView(TextView(this).apply {
            textSize = 14f
            setPadding(0, pad / 2, 0, 0)
            text = "Downloads TV for Remote Desk Host, inside the VPN. Keep this app OUT of Surfshark's Bypasser; Remote Desk Host stays IN it."
        })
        status = TextView(this).apply { textSize = 16f; setPadding(0, pad / 2, 0, pad / 2) }
        layout.addView(status)
        loginButton = Button(this).apply { text = "TV login"; isAllCaps = false; setOnClickListener { showTvSettings() } }
        checkButton = Button(this).apply { text = "Check VPN route"; isAllCaps = false; setOnClickListener { checkTvRoute() } }
        layout.addView(loginButton)
        layout.addView(checkButton)
        setContentView(ScrollView(this).apply { addView(layout) })
        loginButton.requestFocus()
    }

    override fun onResume() {
        super.onResume()
        refresh()
        if (TvConfig.load(this) != null && TvNet.last == null) checkTvRoute()
    }

    private fun refresh() {
        val c = TvNet.last
        status.text = buildString {
            appendLine(if (TvConfig.load(this@TvActivity) != null) "● TV login saved" else "○ No TV login yet")
            appendLine(when {
                c == null -> "○ VPN route not checked yet"
                c.viaVpn -> "● Downloads go through the VPN (${c.downloadIp})"
                c.ok -> "○ Downloads NOT through the VPN"
                else -> "○ Blocked: no VPN route"
            })
        }
    }


    private fun showTvSettings() {
        val pad = (16 * resources.displayMetrics.density).toInt()
        val saved = TvConfig.load(this)
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(pad, pad / 2, pad, 0) }
        fun label(t: String) = TextView(this).apply { text = t; setPadding(0, pad / 2, 0, 0) }
        val server = EditText(this).apply {
            hint = "http://server:port (or paste a whole stream link)"
            setSingleLine(); inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setText(saved?.server ?: "")
        }
        val user = EditText(this).apply { hint = "Username"; setSingleLine(); setText(saved?.user ?: "") }
        val pass = EditText(this).apply {
            hint = if (saved != null) "Password (leave blank to keep)" else "Password"
            setSingleLine(); inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        val vpn = CheckBox(this).apply {
            text = "Only download TV through the VPN (recommended)"
            isChecked = TvConfig.requireVpn(this@TvActivity)
        }
        box.addView(label("The box downloads TV from your provider and passes it to the iPhone. This login stays on the box."))
        box.addView(label("Server")); box.addView(server)
        box.addView(label("Username")); box.addView(user)
        box.addView(label("Password")); box.addView(pass)
        box.addView(vpn)

        AlertDialog.Builder(this)
            .setTitle("TV to iPhone")
            .setView(ScrollView(this).apply { addView(box) })
            .setPositiveButton("Save & check") { _, _ ->
                val parsed = TvConfig.parseServer(server.text.toString())
                if (parsed == null) {
                    message("TV login", "That server address doesn't look right. It should look like http://name.com:8080")
                    return@setPositiveButton
                }
                val u = user.text.toString().trim().ifEmpty { parsed.second ?: "" }
                val p = pass.text.toString().trim().ifEmpty { parsed.third ?: saved?.pass ?: "" }
                if (u.isEmpty() || p.isEmpty()) {
                    message("TV login", "Enter the username and password too.")
                    return@setPositiveButton
                }
                TvConfig.setRequireVpn(this, vpn.isChecked)
                TvConfig.save(this, TvConfig.Login(parsed.first, u, p))
                checkTvRoute()
            }
            .setNeutralButton(if (saved != null) "Remove login" else "Cancel") { _, _ ->
                if (saved != null) TvConfig.clear(this)
            }
            .setNegativeButton(if (saved != null) "Check VPN route" else "Close") { _, _ ->
                if (saved != null) checkTvRoute()
            }
            .show()
    }

    private fun checkTvRoute() {
        checkButton.isEnabled = false
        checkButton.text = "Checking the route…"
        Thread {
            val c = TvNet.check(this)
            runOnUiThread {
                checkButton.isEnabled = true
                checkButton.text = "Check VPN route"
                message(if (c.viaVpn) "TV route: VPN ✓" else "TV route: not through VPN", buildString {
                    appendLine(c.message)
                    appendLine()
                    appendLine("TV downloads leave from: ${c.downloadIp ?: "unknown"}")
                    appendLine("Your home connection is: ${c.homeIp ?: "unknown"}")
                    if (c.viaVpn && c.homeIp != null) appendLine("\nThese are different, so the provider sees the VPN, not your home.")
                    if (c.viaVpn && c.homeIp == null) appendLine("\n\"Unknown\" is good here: this app is locked inside the VPN.")
                })
                refresh()
            }
        }.start()
    }

    private fun message(title: String, text: String) {
        AlertDialog.Builder(this).setTitle(title).setMessage(text).setPositiveButton("OK", null).show()
    }

}
