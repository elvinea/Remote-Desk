package com.remotedesk.host

import android.content.Context
import android.util.Log
import org.json.JSONObject

/**
 * Finds the IPTV provider's login server when the provider hides it in MyTVOnline.
 * While the user makes MyTVOnline log in again, this watches (through the box's own ADB)
 * which internet servers MyTVOnline connects to. The TV helper then tries the saved
 * username/password on each one and keeps the one that accepts them.
 */
object TvServerFinder {
    private const val TAG = "RemoteDeskFinder"

    @Volatile var status: String? = null
        private set
    @Volatile var result: String? = null   // message to show when finished
    @Volatile var running = false
        private set

    fun start(ctx: Context, seconds: Int = 45) {
        if (running) return
        running = true
        result = null
        val app = ctx.applicationContext
        Thread {
            result = try {
                find(app, seconds)
            } catch (e: Exception) {
                Log.w(TAG, "Find failed", e)
                "Something went wrong: ${e.message}"
            }
            status = null
            running = false
        }.start()
    }

    private fun find(ctx: Context, seconds: Int): String {
        status = "Getting ready…"
        val packages = AdbBridge.output(ctx, "pm list packages -U")
            ?: return "This needs the ADB setup (\"Set up full control\") to be done first."
        // package:tv.formuler.mol uid:10057
        val apps = packages.lines().mapNotNull { line ->
            val pkg = line.substringAfter("package:", "").substringBefore(' ').trim()
            val uid = line.substringAfter("uid:", "").trim().substringBefore(',').toIntOrNull()
            if (pkg.isEmpty() || uid == null) null else uid to pkg
        }
        val wanted = apps.filter { (_, pkg) ->
            val p = pkg.lowercase()
            ("mol" in p || "mytv" in p || "formuler" in p) && !p.startsWith("com.remotedesk")
        }.toMap()
        if (wanted.isEmpty()) return "Couldn't find MyTVOnline on this box."
        Log.i(TAG, "Watching ${wanted.values}")

        val seen = HashMap<String, Int>()
        // Remember the log position so we only read what MyTVOnline writes from now on.
        val since = AdbBridge.output(ctx, "date '+%m-%d %H:%M:%S.000'")?.trim()
        val until = System.currentTimeMillis() + seconds * 1000L
        while (System.currentTimeMillis() < until) {
            val left = (until - System.currentTimeMillis()) / 1000
            status = "Watching MyTVOnline… ${left}s left (${seen.size} servers seen)"
            val text = AdbBridge.output(ctx, "cat /proc/net/tcp /proc/net/tcp6 2>/dev/null") ?: ""
            for (line in text.lines()) {
                val f = line.trim().split(Regex("\\s+"))
                if (f.size < 8 || !f[0].endsWith(":")) continue
                val state = f[3]
                if (state != "01" && state != "02") continue
                val uid = f[7].toIntOrNull() ?: continue
                if (uid !in wanted) continue
                val remote = endpoint(f[2]) ?: continue
                seen[remote] = (seen[remote] ?: 0) + 1
            }
            Thread.sleep(250)
        }
        // Server names from the log (works even behind CDNs where an address alone doesn't).
        val named = LinkedHashSet<String>()
        if (!since.isNullOrBlank()) {
            val log = AdbBridge.output(ctx, "logcat -d -T '$since' 2>/dev/null") ?: ""
            val urlRe = Regex("(https?)://([A-Za-z0-9.-]+\\.[A-Za-z]{2,})(:\\d+)?")
            for (m in urlRe.findAll(log)) {
                val host = m.groupValues[2].lowercase()
                if (IGNORE_HOSTS.any { host == it || host.endsWith(".$it") }) continue
                named += "${m.groupValues[1]}://$host${m.groupValues[3]}"
            }
            Log.i(TAG, "Names from the log: ${named.size}")
        }
        if (seen.isEmpty() && named.isEmpty()) {
            return "MyTVOnline didn't connect to anything while I was watching. Try again, and in MyTVOnline go to Change Playlist and select your playlist (or refresh it) during the countdown."
        }
        val candidates = (named.toList() + seen.entries.sortedByDescending { it.value }.map { it.key }).distinct().take(20)
        status = "Testing ${candidates.size} servers with your login…"
        val reply = TvBridge.probe(ctx, candidates)
        val found = reply.optString("found")
        return if (found.isNotEmpty()) {
            "Found it: $found\n\nRemote Desk TV now uses this server. On the iPhone, go to the TV tab → ⋯ → Reload channels."
        } else {
            "Tried ${candidates.size} servers MyTVOnline used, but none accepted the login:\n" +
                reply.optString("details") +
                "\n\nThe provider's server may need its name rather than its address. Ask your provider for the \"Xtream DNS / server URL\"."
        }
    }

    /** Apps installed by the user (where a provider's TV app would be). */
    fun userApps(ctx: Context): List<Pair<String, String>> {
        val pm = ctx.packageManager
        return pm.getInstalledApplications(0)
            .filter { (it.flags and android.content.pm.ApplicationInfo.FLAG_SYSTEM) == 0 || it.packageName.lowercase().let { p -> "mol" in p || "mytv" in p } }
            .filter { !it.packageName.startsWith("com.remotedesk") && SKIP_APPS.none { s -> it.packageName.startsWith(s) } }
            .map { it.packageName to pm.getApplicationLabel(it).toString() }
            .sortedBy { it.second.lowercase() }
    }

    /**
     * Looks inside an app's own install file for server addresses (providers often build
     * the address into their app), then has the TV helper test them.
     */
    fun startScanApp(ctx: Context, pkg: String) {
        if (running) return
        running = true
        result = null
        val app = ctx.applicationContext
        Thread {
            result = try {
                scanApp(app, pkg)
            } catch (e: Exception) {
                Log.w(TAG, "Scan failed", e)
                "Couldn't read that app: ${e.message}"
            }
            status = null
            running = false
        }.start()
    }

    private fun scanApp(ctx: Context, pkg: String): String {
        status = "Reading the app…"
        val info = ctx.packageManager.getApplicationInfo(pkg, 0)
        val files = listOfNotNull(info.sourceDir) + (info.splitSourceDirs?.toList() ?: emptyList())
        val urlRe = Regex("(https?)://([A-Za-z0-9.-]+\\.[A-Za-z]{2,}|\\d{1,3}(?:\\.\\d{1,3}){3})(:\\d{2,5})?")
        val found = LinkedHashSet<String>()
        for (path in files) {
            java.util.zip.ZipFile(path).use { zip ->
                for (entry in zip.entries()) {
                    val n = entry.name
                    if (entry.isDirectory || entry.size > 40L * 1024 * 1024) continue
                    if (!(n.endsWith(".dex") || n == "resources.arsc" || n.endsWith(".xml") || n.startsWith("assets/") || n.endsWith(".json") || n.endsWith(".properties"))) continue
                    val bytes = zip.getInputStream(entry).use { it.readBytes() }
                    // Plain text and UTF-16 (used in some resources).
                    val texts = listOf(String(bytes, Charsets.ISO_8859_1), String(bytes, Charsets.UTF_16LE))
                    for (t in texts) for (m in urlRe.findAll(t)) {
                        val host = m.groupValues[2].lowercase()
                        if (IGNORE_HOSTS.any { host == it || host.endsWith(".$it") }) continue
                        found += "${m.groupValues[1]}://$host${m.groupValues[3]}"
                    }
                }
            }
        }
        Log.i(TAG, "Addresses in $pkg: ${found.size}")
        if (found.isEmpty()) return "No server addresses found inside that app. It may fetch them online, so try the other search, or ask your provider for the \"Xtream DNS\"."
        val candidates = found.toList().take(60)
        status = "Testing ${candidates.size} addresses found in the app…"
        val reply = TvBridge.probe(ctx, candidates)
        val ok = reply.optString("found")
        return if (ok.isNotEmpty()) {
            "Found it: $ok\n\nRemote Desk TV now uses this server. On the iPhone, go to the TV tab → ⋯ → Reload channels."
        } else {
            "Found ${candidates.size} addresses in the app. None looked like a login server that accepts your login:\n\n" +
                reply.optString("details") +
                "\n\nIf one of these looks like your provider, type it into Remote Desk TV → TV login → Server, then reload channels on the iPhone."
        }
    }

    private val SKIP_APPS = listOf("com.google", "com.android", "com.surfshark", "org.videolan", "com.mxtech", "com.netflix", "com.amazon", "com.disney")

    private val IGNORE_HOSTS = listOf(
        "google.com", "googleapis.com", "gstatic.com", "android.com", "googlevideo.com", "doubleclick.net",
        "facebook.com", "crashlytics.com", "firebaseio.com", "app-measurement.com", "surfshark.com",
        "ipify.org", "w3.org", "apache.org", "xmlpull.org", "schemas.android.com", "example.com", "github.com", "jetbrains.com", "kotlinlang.org", "exoplayer.dev", "googlesource.com", "mozilla.org", "openssl.org", "apple.com", "microsoft.com", "adobe.com", "youtube.com", "twitter.com", "instagram.com", "bit.ly", "goo.gl",
        "tmdb.org", "themoviedb.org", "imdb.com",
    )

    /** "0100007F:1F90" (or the 32-hex IPv6 form) → "1.2.3.4:8080"; null for local/private addresses. */
    private fun endpoint(hex: String): String? {
        val (addr, portHex) = hex.split(':').takeIf { it.size == 2 } ?: return null
        val port = portHex.toIntOrNull(16) ?: return null
        val v4hex = when (addr.length) {
            8 -> addr
            32 -> if (addr.startsWith("0000000000000000FFFF0000")) addr.substring(24) else return null
            else -> return null
        }
        // /proc stores each 32-bit word in host (little-endian) order.
        val b = (0 until 4).map { v4hex.substring(it * 2, it * 2 + 2).toInt(16) }.reversed()
        val ip = b.joinToString(".")
        if (port == 53 || port == 853) return null
        if (b[0] == 10 || b[0] == 127 || b[0] == 0 || (b[0] == 192 && b[1] == 168) ||
            (b[0] == 172 && b[1] in 16..31) || (b[0] == 100 && b[1] in 64..127) || (b[0] == 169 && b[1] == 254)) return null
        return "$ip:$port"
    }
}
