package com.remotedesk.host

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.text.InputType
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.net.URLEncoder
import java.io.File

/**
 * Settings screen on the box: start/stop hosting, pair a device (QR code),
 * turn on control, manage paired devices.
 */
class MainActivity : Activity() {
    private val REQ_CAPTURE = 1
    private val REQ_PERMS = 2

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var status: TextView
    private lateinit var hostButton: Button
    private lateinit var pairButton: Button
    private lateinit var controlButton: Button
    private lateinit var devicesButton: Button
    private lateinit var adbButton: Button
    private lateinit var tvButton: Button
    private lateinit var qrImage: ImageView
    private lateinit var qrText: TextView
    private var pairing: PairingSession? = null

    private val refresher = object : Runnable {
        override fun run() {
            refresh()
            handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pad = (24 * resources.displayMetrics.density).toInt()

        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(pad, pad, pad, pad)
        }

        layout.addView(TextView(this).apply {
            text = "Remote Desk Host ${BuildConfigVersion.NAME}"
            textSize = 24f
        })
        status = TextView(this).apply { textSize = 16f; setPadding(0, pad / 2, 0, pad / 2) }
        layout.addView(status)

        hostButton = button("Start hosting") { toggleHosting() }
        pairButton = button("Pair new device") { showPairing() }
        controlButton = button("Turn on control (Accessibility)") { openAccessibilitySettings() }
        adbButton = button("Set up full control (ADB, no PC)") { showAdbSetup() }
        devicesButton = button("Paired devices") { showDevices() }
        tvButton = button("TV to iPhone (login & VPN check)") { showTvSettings() }
        listOf(hostButton, pairButton, controlButton, adbButton, devicesButton, tvButton).forEach { layout.addView(it) }

        qrImage = ImageView(this).apply { visibility = View.GONE }
        qrText = TextView(this).apply { textSize = 18f; gravity = Gravity.CENTER; visibility = View.GONE }
        layout.addView(qrImage, LinearLayout.LayoutParams(600, 600).apply { topMargin = pad })
        layout.addView(qrText)

        layout.addView(TextView(this).apply {
            textSize = 13f
            setPadding(0, pad, 0, 0)
            text = deviceReport()
        })

        setContentView(ScrollView(this).apply { addView(layout) })
        hostButton.requestFocus()
    }

    override fun onResume() {
        super.onResume()
        handler.post(refresher)
    }

    override fun onPause() {
        super.onPause()
        handler.removeCallbacks(refresher)
    }

    private fun button(label: String, onClick: () -> Unit) = Button(this).apply {
        text = label
        isAllCaps = false
        setOnClickListener { onClick() }
    }

    private fun refresh() {
        val service = HostService.instance
        val hosting = service != null
        val control = controlEnabled()
        val connected = service?.server?.connectedNames.orEmpty()

        status.text = buildString {
            appendLine(if (hosting) "● Hosting on ${localAddress() ?: "this network"}" else "○ Not hosting")
            appendLine(if (control) "● Control is on" else "○ Control is off (view only)")
            appendLine(if (AdbBridge.connected) "● Full keys on (ADB)" else "○ Full keys off (set up ADB for arrows/Enter)")
            if (connected.isNotEmpty()) appendLine("Connected: ${connected.joinToString()}")
            if (TvConfig.load(this@MainActivity) != null) {
                val c = TvNet.last
                appendLine(when {
                    c == null -> "○ TV: login saved (route not checked yet)"
                    c.viaVpn -> "● TV: downloads go through the VPN (${c.downloadIp})"
                    c.ok -> "○ TV: downloads NOT through the VPN"
                    else -> "○ TV: blocked, no VPN route"
                })
            }
        }
        hostButton.text = if (hosting) "Stop hosting" else "Start hosting"
        pairButton.isEnabled = hosting
        controlButton.text = if (control) "Control is on (Accessibility settings)" else "Turn on control (Accessibility)"

        val p = pairing
        if (p != null && qrImage.visibility == View.VISIBLE) {
            if (p.used) {
                qrText.text = "Paired. You can close this."
                qrImage.visibility = View.GONE
            } else if (!p.active) {
                qrText.text = "Code expired. Tap Pair new device for a new one."
                qrImage.visibility = View.GONE
            } else {
                val left = (p.expiresAt - System.currentTimeMillis()) / 1000
                qrText.text = "Code ${p.code.take(3)} ${p.code.drop(3)} · expires in ${left / 60}:${"%02d".format(left % 60)}"
            }
        }
    }

    // MARK: hosting

    private fun toggleHosting() {
        if (HostService.instance != null) {
            startService(Intent(this, HostService::class.java).setAction(HostService.ACTION_STOP))
            return
        }
        val needed = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= 33) needed += Manifest.permission.POST_NOTIFICATIONS
        val missing = needed.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isNotEmpty()) {
            requestPermissions(missing.toTypedArray(), REQ_PERMS)
        } else {
            askForCapture()
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_PERMS) askForCapture() // carry on even if sound was refused
    }

    private fun askForCapture() {
        val mpm = getSystemService(MediaProjectionManager::class.java)
        @Suppress("DEPRECATION")
        startActivityForResult(mpm.createScreenCaptureIntent(), REQ_CAPTURE)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_CAPTURE && resultCode == RESULT_OK && data != null) {
            startForegroundService(Intent(this, HostService::class.java)
                .setAction(HostService.ACTION_START)
                .putExtra(HostService.EXTRA_CODE, resultCode)
                .putExtra(HostService.EXTRA_DATA, data))
        }
    }

    // MARK: pairing

    private fun showPairing() {
        val server = HostService.instance?.server ?: return
        val addr = localAddress() ?: run {
            qrText.text = "Couldn't find this box's network address."
            qrText.visibility = View.VISIBLE
            return
        }
        pairing?.cancel()
        val p = PairingSession()
        pairing = p
        server.pairing = p

        val url = "remotedesk://pair?v=$PROTOCOL_VERSION&id=${HostIdentity.hostId}" +
            "&name=${URLEncoder.encode(HostIdentity.hostName(this), "UTF-8").replace("+", "%20")}" +
            "&kind=android&fp=${HostIdentity.fingerprint}&code=${p.code}&addr=$addr:$PORT"

        qrImage.setImageBitmap(qr(url, 600))
        qrImage.visibility = View.VISIBLE
        qrText.visibility = View.VISIBLE
        refresh()
    }

    private fun qr(text: String, size: Int): Bitmap {
        val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size)
        val pixels = IntArray(size * size) { i -> if (matrix.get(i % size, i / size)) Color.BLACK else Color.WHITE }
        return Bitmap.createBitmap(pixels, size, size, Bitmap.Config.ARGB_8888)
    }

    private fun showDevices() {
        val store = HostService.instance?.devices ?: DeviceStore(this)
        val list = store.all()
        if (list.isEmpty()) {
            AlertDialog.Builder(this).setTitle("Paired devices").setMessage("None yet.").setPositiveButton("OK", null).show()
            return
        }
        AlertDialog.Builder(this)
            .setTitle("Tap a device to remove it")
            .setItems(list.map { it.name }.toTypedArray()) { _, which ->
                val d = list[which]
                AlertDialog.Builder(this)
                    .setMessage("Remove ${d.name}? It will need to pair again.")
                    .setPositiveButton("Remove") { _, _ ->
                        HostService.instance?.server?.disconnect(d.id)
                        store.remove(d.id)
                    }
                    .setNegativeButton("Cancel", null)
                    .show()
            }
            .setNegativeButton("Close", null)
            .show()
    }

    // MARK: control

    /**
     * Some boxes (e.g. Formuler) hide the standard Accessibility screen and show
     * "No application can handle this action" instead of failing properly.
     * So show the steps first, with buttons that only try screens that really exist.
     */
    private fun openAccessibilitySettings() {
        val me = ComponentName(this, InputService::class.java).flattenToString()
        val msg = buildString {
            appendLine("1. Open this box's Settings.")
            appendLine("2. Find Accessibility (often under Device Preferences, System or Advanced).")
            appendLine("3. Turn on \"Remote Desk control\" and accept the warning.")
            appendLine()
            appendLine("If there's no Accessibility menu, turn it on once from a PC with ADB:")
            appendLine("adb shell settings put secure enabled_accessibility_services $me")
            appendLine("adb shell settings put secure accessibility_enabled 1")
        }
        AlertDialog.Builder(this)
            .setTitle("Turn on control")
            .setMessage(msg)
            .setPositiveButton("Open Accessibility") { _, _ -> tryOpen(accessibilityIntents()) }
            .setNeutralButton("Open Settings") { _, _ -> tryOpen(settingsIntents()) }
            .setNegativeButton("Close", null)
            .show()
    }

    private fun accessibilityIntents() = listOf(
        Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS),
        Intent().setClassName("com.android.tv.settings", "com.android.tv.settings.accessibility.AccessibilityActivity"),
        Intent().setClassName("com.android.settings", "com.android.settings.Settings\$AccessibilitySettingsActivity"),
    )

    private fun settingsIntents() = listOf(
        Intent().setClassName("com.android.tv.settings", "com.android.tv.settings.MainSettings"),
        Intent(Settings.ACTION_SETTINGS),
        Intent().setClassName("com.android.settings", "com.android.settings.Settings"),
    )

    /** Opens the first intent that resolves to a real screen (not the system's "can't handle" stub). */
    private fun tryOpen(intents: List<Intent>) {
        for (intent in intents) {
            val target = packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo ?: continue
            if (target.packageName == "android" || !target.exported) continue
            try {
                startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return
            } catch (_: Exception) {
                // try the next one
            }
        }
        AlertDialog.Builder(this)
            .setMessage("This box won't let apps open that screen. Open its Settings from the home screen instead, or use the ADB commands.")
            .setPositiveButton("OK", null)
            .show()
    }

    // MARK: ADB setup (no PC)

    private fun showAdbSetup() {
        val msg = buildString {
            appendLine("This turns on control and full key presses (arrows, Enter, Back, letters) without a PC.")
            appendLine()
            appendLine("1. Settings → Device Preferences → About → select Build 7 times (\"You are a developer\").")
            appendLine("2. Settings → Developer options → turn on USB debugging (and Network / ADB debugging if listed).")
            appendLine("3. Come back here and press Connect.")
            appendLine("4. When the box asks \"Allow debugging?\", tick Always allow and choose OK.")
        }
        AlertDialog.Builder(this)
            .setTitle("Full control with ADB")
            .setMessage(msg)
            .setPositiveButton("Connect") { _, _ -> runAdbSetup() }
            .setNeutralButton("Open Settings") { _, _ -> tryOpen(listOf(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)) + settingsIntents()) }
            .setNegativeButton("Close", null)
            .show()
    }

    private fun runAdbSetup() {
        adbButton.isEnabled = false
        adbButton.text = "Connecting… (look for an \"Allow debugging?\" prompt)"
        AdbBridge.setUp(this) { error ->
            runOnUiThread {
                adbButton.isEnabled = true
                adbButton.text = "Set up full control (ADB, no PC)"
                AlertDialog.Builder(this)
                    .setTitle(if (error == null) "Done" else "Couldn't connect")
                    .setMessage(error ?: "Control and full key presses are on. You can turn USB debugging off later if you only need taps and typing; arrows and Enter need it left on.")
                    .setPositiveButton("OK", null)
                    .show()
                refresh()
            }
        }
    }

    // MARK: TV relay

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
            isChecked = TvConfig.requireVpn(this@MainActivity)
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
                val p = pass.text.toString().ifEmpty { parsed.third ?: saved?.pass ?: "" }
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
        tvButton.isEnabled = false
        tvButton.text = "Checking the route…"
        Thread {
            val c = TvNet.check(this)
            runOnUiThread {
                tvButton.isEnabled = true
                tvButton.text = "TV to iPhone (login & VPN check)"
                message(if (c.viaVpn) "TV route: VPN ✓" else "TV route: not through VPN", buildString {
                    appendLine(c.message)
                    appendLine()
                    appendLine("TV downloads leave from: ${c.downloadIp ?: "unknown"}")
                    appendLine("Your home connection is: ${c.homeIp ?: "unknown"}")
                    if (c.viaVpn) appendLine("\nThese are different, so the provider sees the VPN, not your home.")
                })
                refresh()
            }
        }.start()
    }

    private fun message(title: String, text: String) {
        AlertDialog.Builder(this).setTitle(title).setMessage(text).setPositiveButton("OK", null).show()
    }

    // MARK: helpers

    private fun controlEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
        val me = ComponentName(this, InputService::class.java).flattenToString()
        return enabled.split(':').any { it.equals(me, ignoreCase = true) }
    }

    private fun localAddress(): String? = HomeNetwork.address(this)

    private fun deviceReport(): String {
        val rooted = listOf("/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su", "/data/adb/magisk").any { File(it).exists() }
        val adb = Settings.Global.getInt(contentResolver, Settings.Global.ADB_ENABLED, 0) == 1
        return "Device: ${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}) · " +
            "${Build.SUPPORTED_ABIS.firstOrNull()} · rooted: ${if (rooted) "probably" else "no"} · ADB: ${if (adb) "on" else "off"}"
    }
}
