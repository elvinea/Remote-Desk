package com.remotedesk.host

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.IBinder
import android.os.Parcel
import android.util.Log
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URLEncoder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Talks to the Remote Desk TV helper app on the same box. The helper does the provider
 * downloads inside the VPN; this app (which bypasses the VPN so the phone can reach it)
 * only passes requests and replies along, over 127.0.0.1.
 */
object TvBridge {
    const val PACKAGE = "com.remotedesk.tv"
    private const val SERVICE = "com.remotedesk.tv.TvRelayService"
    private const val TAG = "RemoteDeskTvBridge"

    class Reply(val status: Int, val contentType: String, val body: ByteArray)

    @Volatile private var endpoint: Pair<Int, String>? = null
    @Volatile private var bound = false
    private var latch = CountDownLatch(1)

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            Thread {
                endpoint = try {
                    val data = Parcel.obtain()
                    val reply = Parcel.obtain()
                    try {
                        service?.transact(IBinder.FIRST_CALL_TRANSACTION, data, reply, 0)
                        reply.readString()?.split(' ')?.takeIf { it.size == 2 }?.let { it[0].toInt() to it[1] }
                    } finally {
                        data.recycle(); reply.recycle()
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Couldn't get the TV helper's address: $e")
                    null
                }
                latch.countDown()
            }.start()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            endpoint = null
        }

        override fun onBindingDied(name: ComponentName?) {
            endpoint = null
            bound = false
        }
    }

    fun installed(ctx: Context): Boolean = try {
        ctx.packageManager.getPackageInfo(PACKAGE, 0); true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    /** Status in the same shape as before, so the phone can show it. */
    fun info(ctx: Context): JSONObject {
        if (!installed(ctx)) {
            return JSONObject().put("type", "tvInfo").put("configured", false)
                .put("message", "Install the Remote Desk TV helper app on the box.")
        }
        return JSONObject(String(call(ctx, "/info").ok().body))
    }

    fun list(ctx: Context): JSONObject = JSONObject(String(call(ctx, "/list").ok().body))

    fun get(ctx: Context, path: String): Reply = call(ctx, "/get?p=" + URLEncoder.encode(path, "UTF-8"))

    /** Asks the helper to try the saved login on each "ip:port"; it saves the first that works. */
    fun probe(ctx: Context, candidates: List<String>): JSONObject =
        JSONObject(String(call(ctx, "/probe?c=" + URLEncoder.encode(candidates.joinToString(","), "UTF-8"), 15 * 60_000).ok().body))

    fun stop(ctx: Context) {
        try { call(ctx, "/stop") } catch (_: Exception) {}
    }

    private fun Reply.ok(): Reply {
        if (status != 200) throw IOException(String(body).ifBlank { "The TV helper returned $status." })
        return this
    }

    private fun call(ctx: Context, target: String, timeoutMs: Int = 40_000): Reply {
        val (port, token) = ensure(ctx)
        return try {
            request(port, token, target, timeoutMs)
        } catch (e: IOException) {
            // The helper may have been restarted: bind again once.
            endpoint = null
            val (p2, t2) = ensure(ctx)
            request(p2, t2, target, timeoutMs)
        }
    }

    @Synchronized
    private fun ensure(ctx: Context): Pair<Int, String> {
        endpoint?.let { return it }
        if (!installed(ctx)) throw IOException("The Remote Desk TV helper app isn't installed on the box.")
        latch = CountDownLatch(1)
        if (bound) {
            try { ctx.applicationContext.unbindService(connection) } catch (_: Exception) {}
            bound = false
        }
        val intent = Intent().setComponent(ComponentName(PACKAGE, SERVICE))
        bound = ctx.applicationContext.bindService(intent, connection, Context.BIND_AUTO_CREATE)
        if (!bound) throw IOException("Couldn't start the Remote Desk TV helper. Reinstall both apps from the same download.")
        latch.await(8, TimeUnit.SECONDS)
        return endpoint ?: throw IOException("The Remote Desk TV helper didn't answer.")
    }

    private fun request(port: Int, token: String, target: String, timeoutMs: Int): Reply {
        Socket().use { s ->
            s.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 3000)
            s.soTimeout = timeoutMs
            s.getOutputStream().apply {
                write("GET $target HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Token: $token\r\nConnection: close\r\n\r\n".toByteArray())
                flush()
            }
            val input = BufferedInputStream(s.getInputStream())
            val head = StringBuilder()
            while (!head.endsWith("\r\n\r\n")) {
                val b = input.read()
                if (b < 0) throw IOException("The TV helper closed the connection.")
                head.append(b.toChar())
                if (head.length > 16 * 1024) throw IOException("Bad reply from the TV helper.")
            }
            val lines = head.trim().split("\r\n")
            val status = lines.first().split(' ').getOrNull(1)?.toIntOrNull() ?: 502
            fun header(name: String) = lines.firstOrNull { it.startsWith("$name:", ignoreCase = true) }?.substringAfter(':')?.trim()
            val type = header("Content-Type") ?: "application/octet-stream"
            val length = header("Content-Length")?.toIntOrNull()
            val body = if (length != null) {
                ByteArray(length).also { var off = 0; while (off < length) { val n = input.read(it, off, length - off); if (n < 0) throw IOException("Short reply from the TV helper."); off += n } }
            } else {
                ByteArrayOutputStream().also { input.copyTo(it) }.toByteArray()
            }
            return Reply(status, type, body)
        }
    }
}
