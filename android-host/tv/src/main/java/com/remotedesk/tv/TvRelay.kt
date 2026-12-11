package com.remotedesk.tv

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.KeyStore
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/*
 * TV relay: the box downloads live TV from the IPTV provider (through the VPN)
 * and passes it, untouched, to the iPhone as HLS. Nothing is decoded or re-encoded.
 * The provider login never leaves the box.
 */

private const val TV_TAG = "RemoteDeskTv"

// ---------------------------------------------------------------------------------------------
// Login storage (encrypted with a key that lives in the box's Android Keystore)
// ---------------------------------------------------------------------------------------------

object TvConfig {
    data class Login(val server: String, val user: String, val pass: String)

    private const val PREFS = "tv"
    private const val ALIAS = "remotedesk-tv-login"

    fun load(ctx: Context): Login? {
        val blob = prefs(ctx).getString("login", null) ?: return null
        return try {
            val o = JSONObject(decrypt(blob))
            Login(o.getString("server"), o.getString("user"), o.getString("pass"))
        } catch (e: Exception) {
            Log.w(TV_TAG, "Couldn't read the saved TV login: $e")
            null
        }
    }

    fun save(ctx: Context, login: Login) {
        val o = JSONObject().put("server", login.server).put("user", login.user).put("pass", login.pass)
        prefs(ctx).edit().putString("login", encrypt(o.toString())).apply()
        TvNet.forget()
    }

    fun clear(ctx: Context) {
        prefs(ctx).edit().remove("login").apply()
        TvRelay.stop()
    }

    /** On by default: refuse to download TV unless it is going through the VPN. */
    fun requireVpn(ctx: Context): Boolean = prefs(ctx).getBoolean("requireVpn", true)

    fun setRequireVpn(ctx: Context, on: Boolean) {
        prefs(ctx).edit().putBoolean("requireVpn", on).apply()
        TvNet.forget()
    }

    /**
     * Accepts "http://host:port", "host:port" or a whole stream link
     * ("http://host:port/live/USER/PASS/123.ts"). Returns (server, user?, pass?).
     */
    fun parseServer(input: String): Triple<String, String?, String?>? {
        var s = input.trim()
        if (s.isEmpty()) return null
        if (!s.contains("://")) s = "http://$s"
        val url = try { URL(s) } catch (_: Exception) { return null }
        if (url.host.isNullOrBlank()) return null
        val server = "${url.protocol}://${url.host}${if (url.port != -1) ":${url.port}" else ""}"
        val parts = url.path.split('/').filter { it.isNotEmpty() }
        val i = parts.indexOfFirst { it == "live" || it == "movie" || it == "series" }
        return if (i >= 0 && parts.size >= i + 3) {
            Triple(server, pathDecode(parts[i + 1]), pathDecode(parts[i + 2]))
        } else {
            Triple(server, null, null)
        }
    }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Decodes %XX in a URL path segment, keeping "+" as a plus (it isn't a space in paths). */
    private fun pathDecode(s: String): String = URLDecoder.decode(s.replace("+", "%2B"), "UTF-8")

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return gen.generateKey()
    }

    private fun encrypt(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        return Base64.encodeToString(c.iv + c.doFinal(plain.toByteArray()), Base64.NO_WRAP)
    }

    private fun decrypt(blob: String): String {
        val all = Base64.decode(blob, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, all, 0, 12))
        return String(c.doFinal(all, 12, all.size - 12))
    }
}

// ---------------------------------------------------------------------------------------------
// Routing: TV downloads go through the VPN, and we check that for real
// ---------------------------------------------------------------------------------------------

object TvNet {
    /**
     * Result of the route check.
     * ok = TV downloads are allowed; viaVpn = they leave through the VPN (checked by comparing
     * the public IP seen through the VPN with the home connection's public IP).
     */
    data class Check(
        val ok: Boolean,
        val viaVpn: Boolean,
        val downloadIp: String?,
        val homeIp: String?,
        val message: String,
        val at: Long = System.currentTimeMillis(),
    )

    @Volatile var last: Check? = null
        private set

    fun forget() { last = null }

    /** The home network (Wi-Fi or Ethernet), ignoring any VPN: used only to learn the home IP for comparison. */
    fun homeNetwork(ctx: Context): Network? {
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION")
        return cm.allNetworks.filter { n ->
            val caps = cm.getNetworkCapabilities(n) ?: return@filter false
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        }.sortedByDescending { cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true }.firstOrNull()
    }

    private fun vpnNetwork(ctx: Context): Network? {
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION")
        return cm.allNetworks.firstOrNull {
            cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        }
    }

    /** Checks which way TV downloads would go. Does network calls: never on the UI thread. */
    fun check(ctx: Context): Check {
        val requireVpn = TvConfig.requireVpn(ctx)
        val home = homeNetwork(ctx)
        val homeIp = home?.let { publicIp(it) }
        val vpn = vpnNetwork(ctx)

        val result = if (vpn == null) {
            Check(!requireVpn, false, homeIp, homeIp,
                if (requireVpn) "Blocked: no VPN is available to Remote Desk TV. Turn Surfshark on, and make sure Remote Desk TV is NOT in Surfshark's Bypasser."
                else "Warning: no VPN. TV downloads come straight from your home connection.")
        } else {
            val vpnIp = publicIp(vpn)
            when {
                vpnIp == null -> Check(!requireVpn, false, homeIp, homeIp,
                    if (requireVpn) "Blocked: Surfshark is on but Remote Desk TV can't use it. Remove Remote Desk TV from Surfshark's Bypasser."
                    else "Warning: can't use the VPN. TV downloads come straight from your home connection.")
                homeIp != null && vpnIp == homeIp -> Check(!requireVpn, false, vpnIp, homeIp,
                    if (requireVpn) "Blocked: the VPN route shows your home IP, so it isn't really going through the VPN."
                    else "Warning: TV downloads show your home IP.")
                homeIp == null -> Check(true, true, vpnIp, null,
                    "OK: TV downloads go through the VPN. This app can't reach your home connection directly at all, so it can't download outside the VPN.")
                else -> Check(true, true, vpnIp, homeIp, "OK: TV downloads go through the VPN.")
            }
        }
        last = result
        Log.i(TV_TAG, "Route check: ${result.message}")
        return result
    }

    /**
     * Opens a provider URL through the checked route. Throws if the route isn't allowed.
     * Follows redirects itself (Android won't follow http → https on its own), staying on the same route.
     */
    fun open(ctx: Context, url: String, readTimeoutMs: Int): HttpURLConnection {
        val c = last?.takeIf { System.currentTimeMillis() - it.at < 10 * 60_000 } ?: check(ctx)
        if (!c.ok) throw IOException(c.message)
        val network = if (c.viaVpn) vpnNetwork(ctx) ?: throw IOException("The VPN went away. Check Surfshark on the box.") else homeNetwork(ctx)
        var target = URL(url)
        repeat(6) {
            val conn = (network?.openConnection(target) ?: target.openConnection()) as HttpURLConnection
            conn.connectTimeout = 10_000
            conn.readTimeout = readTimeoutMs
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("User-Agent", "VLC/3.0.20 LibVLC/3.0.20")
            val code = conn.responseCode
            if (code in 300..399 && code != 304) {
                val location = conn.getHeaderField("Location") ?: return conn
                conn.disconnect()
                target = URL(target, location)
                return@repeat
            }
            return conn
        }
        throw IOException("The provider redirected too many times.")
    }

    private fun publicIp(network: Network): String? = try {
        val conn = network.openConnection(URL("https://api.ipify.org")) as HttpURLConnection
        conn.connectTimeout = 6000
        conn.readTimeout = 6000
        conn.inputStream.use { it.readBytes().toString(Charsets.UTF_8).trim() }.takeIf { it.length in 3..45 }
    } catch (e: Exception) {
        Log.w(TV_TAG, "Public IP check failed: $e")
        null
    }
}

// ---------------------------------------------------------------------------------------------
// The relay: channel list, live channels as HLS, channel logos
// ---------------------------------------------------------------------------------------------

object TvRelay {
    class Reply(val status: Int, val contentType: String, val body: ByteArray)

    private val lock = Any()
    private var current: LiveChannel? = null
    private val allowedIcons = ConcurrentHashMap.newKeySet<String>()
    private val iconCache = object : LinkedHashMap<String, ByteArray>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?) = size > 300
    }

    init {
        Thread({
            while (true) {
                Thread.sleep(5000)
                synchronized(lock) {
                    val c = current
                    if (c != null && System.currentTimeMillis() - c.lastUsed > 30_000) {
                        Log.i(TV_TAG, "Channel idle, stopping")
                        c.stop()
                        current = null
                    }
                }
            }
        }, "remotedesk-tv-reaper").apply { isDaemon = true }.start()
    }

    fun stop() = synchronized(lock) {
        current?.stop()
        current = null
    }

    /** Status for the phone: is a login set, and is the route OK. */
    fun info(ctx: Context): JSONObject {
        val login = TvConfig.load(ctx)
        val o = JSONObject().put("type", "tvInfo").put("configured", login != null)
        if (login == null) o.put("message", "No TV login yet. Open Remote Desk TV on the box and enter it.")
        if (login != null) {
            val c = TvNet.check(ctx)
            o.put("ok", c.ok).put("viaVpn", c.viaVpn).put("message", c.message)
        }
        return o
    }

    /** Categories and channels, trimmed to what the phone needs. */
    fun list(ctx: Context): JSONObject {
        val login = TvConfig.load(ctx) ?: throw IOException("No TV login on the box yet. Open Remote Desk TV on the box and enter your TV login.")
        val base = "${login.server}/player_api.php?username=${enc(login.user)}&password=${enc(login.pass)}"
        val catsText = getText(ctx, "$base&action=get_live_categories")
        val streamsText = getText(ctx, "$base&action=get_live_streams")
        if (!catsText.trimStart().startsWith("[") || !streamsText.trimStart().startsWith("[")) {
            throw IOException("The provider didn't accept the login. Check the server, username and password on the box.")
        }
        val cats = JSONArray(catsText)
        val streams = JSONArray(streamsText)

        val outCats = JSONArray()
        for (i in 0 until cats.length()) {
            val c = cats.optJSONObject(i) ?: continue
            outCats.put(JSONObject().put("id", c.optString("category_id")).put("name", c.optString("category_name")))
        }
        allowedIcons.clear()
        val outCh = JSONArray()
        for (i in 0 until streams.length()) {
            val s = streams.optJSONObject(i) ?: continue
            val id = s.optInt("stream_id", -1)
            if (id < 0) continue
            val icon = s.optString("stream_icon").takeIf { it.startsWith("http") }
            if (icon != null) allowedIcons.add(icon)
            outCh.put(JSONObject()
                .put("id", id)
                .put("name", s.optString("name"))
                .put("cat", s.optString("category_id"))
                .put("num", s.optInt("num", 0))
                .apply { if (icon != null) put("icon", icon) })
        }
        Log.i(TV_TAG, "Channel list: ${outCats.length()} categories, ${outCh.length()} channels")
        return JSONObject().put("type", "tvList").put("categories", outCats).put("channels", outCh)
    }

    /**
     * Handles a request from the phone's player:
     *   live/<id>/index.m3u8, live/<id>/<seq>.ts, icon?u=<url>
     */
    fun get(ctx: Context, path: String): Reply {
        try {
            if (path.startsWith("icon?u=")) return icon(ctx, URLDecoder.decode(path.removePrefix("icon?u="), "UTF-8"))

            val parts = path.split('/')
            if (parts.size != 3 || parts[0] != "live") return text(404, "Not found")
            val id = parts[1].toIntOrNull() ?: return text(404, "Bad channel")
            val channel = channel(ctx, id)

            channel.error?.takeIf { it.contains("HEVC") }?.let { return text(415, it) }
            return if (parts[2] == "index.m3u8") {
                val pl = channel.playlist(20_000)
                    ?: return text(503, channel.error ?: "The channel didn't start in time.")
                Reply(200, "application/vnd.apple.mpegurl", pl.toByteArray())
            } else {
                val seq = parts[2].removeSuffix(".ts").toLongOrNull() ?: return text(404, "Bad segment")
                val data = channel.segment(seq) ?: return text(404, "Segment gone")
                Reply(200, "video/mp2t", data)
            }
        } catch (e: Exception) {
            Log.w(TV_TAG, "TV request failed: $e")
            return text(502, e.message ?: "TV request failed")
        }
    }

    private fun channel(ctx: Context, id: Int): LiveChannel = synchronized(lock) {
        val c = current
        if (c != null && c.id == id && !c.dead) {
            c.lastUsed = System.currentTimeMillis()
            return c
        }
        c?.stop()
        val login = TvConfig.load(ctx) ?: throw IOException("No TV login on the box.")
        val url = "${login.server}/live/${enc(login.user)}/${enc(login.pass)}/$id.ts"
        val fresh = LiveChannel(id) {
            val conn = TvNet.open(ctx, url, 15_000)
            val code = conn.responseCode
            if (code != 200) {
                conn.disconnect()
                throw IOException(when (code) {
                    401, 403 -> "The provider refused this channel (HTTP $code). Your login may be wrong, or the box is already using all your connections."
                    404 -> "The provider says this channel doesn't exist (HTTP 404)."
                    else -> "The provider returned HTTP $code."
                })
            }
            conn.inputStream
        }
        current = fresh
        fresh.start()
        return fresh
    }

    /**
     * Tries the saved username/password on each "ip:port" (servers MyTVOnline was seen using).
     * Saves and returns the first one that accepts the login.
     */
    fun probe(ctx: Context, candidates: List<String>): JSONObject {
        val login = TvConfig.load(ctx) ?: throw IOException("Save your username and password in Remote Desk TV first.")
        val details = StringBuilder()
        for (c in candidates) {
            val server = if (c.contains("://")) c.trimEnd('/') else if (c.endsWith(":443")) "https://${c.removeSuffix(":443")}" else if (c.endsWith(":80")) "http://${c.removeSuffix(":80")}" else "http://$c"
            // First ask WITHOUT the login: only a real Xtream server answers with "user_info".
            // The username/password are only ever sent to servers that pass this check, never to
            // the other servers MyTVOnline talks to (logos, updates, analytics…).
            var pre = "no answer"
            val looksXtream = try {
                val conn = TvNet.open(ctx, "$server/player_api.php", 5000)
                val code = conn.responseCode
                val body = (conn.errorStream ?: try { conn.inputStream } catch (_: Exception) { null })
                    ?.use { readLimited(it, 64 * 1024) }?.toString(Charsets.UTF_8).orEmpty()
                pre = "answered HTTP $code" + if (body.isBlank()) " (empty)" else if (body.trimStart().startsWith("<")) " (web page)" else ""
                body.contains("user_info") || body.contains("\"auth\"")
            } catch (e: Exception) {
                false
            }
            if (!looksXtream) {
                details.append("• $server: $pre, not sent\n")
                continue
            }
            val result = try {
                val conn = TvNet.open(ctx, "$server/player_api.php?username=${enc(login.user)}&password=${enc(login.pass)}", 6000)
                val code = conn.responseCode
                if (code != 200) "HTTP $code" else {
                    val o = JSONObject(conn.inputStream.use { readLimited(it, 1024 * 1024) }.toString(Charsets.UTF_8))
                    val auth = o.optJSONObject("user_info")?.optString("auth")
                    if (auth == "1") {
                        TvConfig.save(ctx, login.copy(server = server))
                        Log.i(TV_TAG, "Login server found: $server")
                        return JSONObject().put("found", server)
                    }
                    "login refused"
                }
            } catch (e: Exception) {
                "no answer"
            }
            details.append("• $server: login tried, $result\n")
        }
        return JSONObject().put("details", details.toString().trim())
    }

    private fun icon(ctx: Context, url: String): Reply {
        if (url !in allowedIcons) return text(403, "Not a channel logo")
        synchronized(iconCache) { iconCache[url] }?.let { return Reply(200, "image/*", it) }
        val conn = TvNet.open(ctx, url, 10_000)
        val bytes = conn.inputStream.use { readLimited(it, 512 * 1024) }
        synchronized(iconCache) { iconCache[url] = bytes }
        return Reply(200, conn.contentType ?: "image/*", bytes)
    }

    private fun getText(ctx: Context, url: String): String {
        val conn = TvNet.open(ctx, url, 30_000)
        if (conn.responseCode != 200) {
            val u = conn.url
            throw IOException("The provider returned HTTP ${conn.responseCode} (from ${u.protocol}://${u.host}${if (u.port != -1) ":${u.port}" else ""}${u.path}).")
        }
        return conn.inputStream.use { readLimited(it, 64 * 1024 * 1024) }.toString(Charsets.UTF_8)
    }

    private fun readLimited(input: InputStream, max: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(16 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > max) throw IOException("Response too large")
        }
        return out.toByteArray()
    }

    private fun text(status: Int, msg: String) = Reply(status, "text/plain", msg.toByteArray())
    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")
}

// ---------------------------------------------------------------------------------------------
// One live channel: reads the provider's MPEG-TS and cuts it into HLS segments on keyframes
// ---------------------------------------------------------------------------------------------

class LiveChannel(val id: Int, private val connect: () -> InputStream) {
    private class Segment(val seq: Long, val duration: Double, val data: ByteArray, val discontinuity: Boolean)

    @Volatile var lastUsed = System.currentTimeMillis()
    @Volatile var error: String? = null
        private set
    @Volatile var dead = false
        private set
    @Volatile private var stopped = false
    private var stream: InputStream? = null

    private val segments = ArrayDeque<Segment>()
    private val lock = Object()
    private var nextSeq = 0L

    fun start() {
        Thread({ run() }, "remotedesk-tv-$id").apply { isDaemon = true }.start()
    }

    fun stop() {
        stopped = true
        try { stream?.close() } catch (_: Exception) {}
        synchronized(lock) { lock.notifyAll() }
    }

    /** Live playlist; waits (up to waitMs) until there are enough segments to start playing. */
    fun playlist(waitMs: Long): String? {
        lastUsed = System.currentTimeMillis()
        val deadline = System.currentTimeMillis() + waitMs
        synchronized(lock) {
            while (segments.size < 3 && !dead && System.currentTimeMillis() < deadline) {
                lock.wait(250)
            }
            if (segments.isEmpty()) return null
            val list = segments.toList().takeLast(6)
            return buildString {
                append("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:$TARGET\n")
                append("#EXT-X-MEDIA-SEQUENCE:${list.first().seq}\n")
                for (s in list) {
                    if (s.discontinuity) append("#EXT-X-DISCONTINUITY\n")
                    append("#EXTINF:${"%.3f".format(java.util.Locale.US, s.duration)},\n${s.seq}.ts\n")
                }
            }
        }
    }

    fun segment(seq: Long): ByteArray? {
        lastUsed = System.currentTimeMillis()
        synchronized(lock) { return segments.firstOrNull { it.seq == seq }?.data }
    }

    private fun run() {
        var attempts = 0
        var discontinuity = false
        while (!stopped) {
            try {
                val input = connect()
                stream = input
                attempts = 0
                error = null
                Log.i(TV_TAG, "Channel $id: provider stream open")
                cut(BufferedInputStream(input, 256 * 1024), discontinuity)
                Log.i(TV_TAG, "Channel $id: provider stream ended")
            } catch (e: Exception) {
                if (stopped) break
                error = e.message
                Log.w(TV_TAG, "Channel $id: $e")
                // A refusal (login/connections) won't fix itself by retrying fast.
                if (e is IOException && e.message?.contains("HTTP") == true) attempts = 99
            }
            if (stopped) break
            if (++attempts > 3) break
            discontinuity = true
            Thread.sleep(1000L * attempts)
        }
        dead = true
        synchronized(lock) { lock.notifyAll() }
    }

    /** Reads 188-byte TS packets and groups them into segments that start on video keyframes. */
    private fun cut(input: InputStream, startWithDiscontinuity: Boolean) {
        val pkt = ByteArray(PKT)
        var pmtPid = -1
        var videoPid = -1
        var pcrPid = -1
        var pat: ByteArray? = null
        var pmt: ByteArray? = null
        var pcrNow = -1.0

        val cur = ByteArrayOutputStream(4 * 1024 * 1024)
        var started = false
        var segStartPcr = -1.0
        var segStartWall = 0L
        var discontinuity = startWithDiscontinuity
        val openedAt = System.currentTimeMillis()

        fun elapsed(): Double {
            val wall = (System.currentTimeMillis() - segStartWall) / 1000.0
            if (pcrNow < 0 || segStartPcr < 0) return wall
            val d = pcrNow - segStartPcr
            return if (d < 0 || d > 30) wall else d
        }

        fun beginSegment() {
            cur.reset()
            pat?.let { cur.write(it) }
            pmt?.let { cur.write(it) }
            segStartPcr = pcrNow
            segStartWall = System.currentTimeMillis()
        }

        fun finishSegment(duration: Double) {
            val seg = Segment(nextSeq++, duration.coerceIn(0.1, TARGET.toDouble()), cur.toByteArray(), discontinuity)
            discontinuity = false
            synchronized(lock) {
                segments.addLast(seg)
                while (segments.size > 10) segments.removeFirst()
                lock.notifyAll()
            }
        }

        while (!stopped) {
            if (!readPacket(input, pkt)) return

            val pid = ((pkt[1].toInt() and 0x1F) shl 8) or (pkt[2].toInt() and 0xFF)
            val pusi = pkt[1].toInt() and 0x40 != 0
            val afc = (pkt[3].toInt() shr 4) and 3
            var payload = 4
            var rai = false
            if (afc and 2 != 0) {
                val alen = pkt[4].toInt() and 0xFF
                payload = 5 + alen
                if (alen > 0) {
                    val flags = pkt[5].toInt() and 0xFF
                    rai = flags and 0x40 != 0
                    if (flags and 0x10 != 0 && alen >= 7 && pid == pcrPid) {
                        val base = ((pkt[6].toLong() and 0xFF) shl 25) or ((pkt[7].toLong() and 0xFF) shl 17) or
                            ((pkt[8].toLong() and 0xFF) shl 9) or ((pkt[9].toLong() and 0xFF) shl 1) or
                            ((pkt[10].toLong() and 0xFF) shr 7)
                        pcrNow = base / 90_000.0
                    }
                }
            }

            if (pid == 0 && pusi && payload < PKT) {
                pmtPid = parsePat(pkt, payload)
                pat = pkt.copyOf()
            } else if (pid == pmtPid && pusi && payload < PKT) {
                parsePmt(pkt, payload)?.let { (v, p, codec) ->
                    videoPid = v; pcrPid = p
                    if (codec == 0x24 && error == null) error = "This channel is HEVC (H.265), which the iPhone can't play through this route yet."
                }
                pmt = pkt.copyOf()
            }

            val keyframe = pid == videoPid && pusi && rai
            if (!started) {
                // Start on the first keyframe (or after 5 s if the stream never marks them).
                if (keyframe || (pmt != null && System.currentTimeMillis() - openedAt > 5000)) {
                    started = true
                    beginSegment()
                } else {
                    continue
                }
            } else {
                val e = elapsed()
                if ((keyframe && e >= MIN_SEG) || e >= MAX_SEG) {
                    finishSegment(e)
                    beginSegment()
                }
            }
            if (pid != 0 && pid != pmtPid) cur.write(pkt)
        }
    }

    private fun readPacket(input: InputStream, pkt: ByteArray): Boolean {
        // Find the sync byte, then read the rest of the packet.
        while (true) {
            val b = input.read()
            if (b < 0) return false
            if (b == 0x47) break
        }
        pkt[0] = 0x47
        var off = 1
        while (off < PKT) {
            val n = input.read(pkt, off, PKT - off)
            if (n < 0) return false
            off += n
        }
        return true
    }

    /** Returns the PMT PID of the first program. */
    private fun parsePat(p: ByteArray, payload: Int): Int {
        val sec = payload + 1 + (p[payload].toInt() and 0xFF)
        if (sec + 8 > PKT) return -1
        val len = ((p[sec + 1].toInt() and 0x0F) shl 8) or (p[sec + 2].toInt() and 0xFF)
        var i = sec + 8
        val end = minOf(sec + 3 + len - 4, PKT - 4)
        while (i + 4 <= end) {
            val program = ((p[i].toInt() and 0xFF) shl 8) or (p[i + 1].toInt() and 0xFF)
            val pid = ((p[i + 2].toInt() and 0x1F) shl 8) or (p[i + 3].toInt() and 0xFF)
            if (program != 0) return pid
            i += 4
        }
        return -1
    }

    /** Returns (video PID, PCR PID, video stream type) from a PMT packet. */
    private fun parsePmt(p: ByteArray, payload: Int): Triple<Int, Int, Int>? {
        val sec = payload + 1 + (p[payload].toInt() and 0xFF)
        if (sec + 12 > PKT) return null
        val len = ((p[sec + 1].toInt() and 0x0F) shl 8) or (p[sec + 2].toInt() and 0xFF)
        val pcrPid = ((p[sec + 8].toInt() and 0x1F) shl 8) or (p[sec + 9].toInt() and 0xFF)
        val infoLen = ((p[sec + 10].toInt() and 0x0F) shl 8) or (p[sec + 11].toInt() and 0xFF)
        var i = sec + 12 + infoLen
        val end = minOf(sec + 3 + len - 4, PKT)
        while (i + 5 <= end) {
            val type = p[i].toInt() and 0xFF
            val pid = ((p[i + 1].toInt() and 0x1F) shl 8) or (p[i + 2].toInt() and 0xFF)
            val esLen = ((p[i + 3].toInt() and 0x0F) shl 8) or (p[i + 4].toInt() and 0xFF)
            if (type in VIDEO_TYPES) return Triple(pid, pcrPid, type)
            i += 5 + esLen
        }
        return Triple(-1, pcrPid, 0)
    }

    companion object {
        private const val PKT = 188
        private const val TARGET = 6
        private const val MIN_SEG = 2.0
        private const val MAX_SEG = 5.5
        private val VIDEO_TYPES = setOf(0x01, 0x02, 0x10, 0x1B, 0x24)
    }
}
