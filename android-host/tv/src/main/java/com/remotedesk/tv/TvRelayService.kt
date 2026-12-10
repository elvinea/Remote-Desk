package com.remotedesk.tv

import android.app.Service
import android.content.Intent
import android.os.Binder
import android.os.IBinder
import android.os.Parcel
import android.util.Base64
import android.util.Log
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Remote Desk Host binds to this service (only possible for apps signed with the same key).
 * It answers with "port token" for a small HTTP server on 127.0.0.1, which only accepts
 * requests carrying that token. The host forwards the phone's TV requests here; this app
 * does the downloading, inside the VPN.
 */
class TvRelayService : Service() {
    private var server: ServerSocket? = null
    private val token: String = ByteArray(24).also { SecureRandom().nextBytes(it) }
        .let { Base64.encodeToString(it, Base64.NO_WRAP or Base64.URL_SAFE) }

    private val binder = object : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code == TRANSACTION_GET_ENDPOINT) {
                reply?.writeString("${server?.localPort ?: 0} $token")
                return true
            }
            return super.onTransact(code, data, reply, flags)
        }
    }

    override fun onCreate() {
        super.onCreate()
        val s = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
        server = s
        Thread({ accept(s) }, "remotedesk-tv-loopback").apply { isDaemon = true }.start()
        Log.i(TAG, "TV relay listening on 127.0.0.1:${s.localPort}")
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onDestroy() {
        try { server?.close() } catch (_: Exception) {}
        TvRelay.stop()
        super.onDestroy()
    }

    private fun accept(s: ServerSocket) {
        while (!s.isClosed) {
            val c = try { s.accept() } catch (_: Exception) { break }
            Thread({ handle(c) }, "remotedesk-tv-req").apply { isDaemon = true }.start()
        }
    }

    private fun handle(c: Socket) {
        c.use { sock ->
            sock.soTimeout = 15_000
            val input = BufferedInputStream(sock.getInputStream())
            val head = readHead(input) ?: return
            val lines = head.split("\r\n")
            val target = lines.first().split(' ').getOrNull(1) ?: return
            val given = lines.drop(1).firstOrNull { it.startsWith("X-Token:", ignoreCase = true) }
                ?.substringAfter(':')?.trim().orEmpty()
            val reply = if (!MessageDigest.isEqual(given.toByteArray(), token.toByteArray())) {
                TvRelay.Reply(403, "text/plain", "Forbidden".toByteArray())
            } else {
                route(target)
            }
            sock.soTimeout = 0
            val out = BufferedOutputStream(sock.getOutputStream(), 64 * 1024)
            out.write(("HTTP/1.1 ${reply.status} X\r\nContent-Type: ${reply.contentType}\r\n" +
                "Content-Length: ${reply.body.size}\r\nConnection: close\r\n\r\n").toByteArray())
            out.write(reply.body)
            out.flush()
        }
    }

    private fun route(target: String): TvRelay.Reply {
        val path = target.substringBefore('?')
        val query = target.substringAfter('?', "")
        fun param(name: String) = query.split('&').firstOrNull { it.startsWith("$name=") }
            ?.substringAfter('=')?.let { URLDecoder.decode(it, "UTF-8") }
        return try {
            when (path) {
                "/info" -> json(TvRelay.info(this).toString())
                "/list" -> json(TvRelay.list(this).toString())
                "/get" -> TvRelay.get(this, param("p") ?: "")
                "/stop" -> { TvRelay.stop(); json("{}") }
                "/probe" -> json(TvRelay.probe(this, (param("c") ?: "").split(',').filter { it.isNotBlank() }).toString())
                else -> TvRelay.Reply(404, "text/plain", "Not found".toByteArray())
            }
        } catch (e: Exception) {
            Log.w(TAG, "Request $path failed: $e")
            TvRelay.Reply(502, "text/plain", (e.message ?: "TV request failed").toByteArray())
        }
    }

    private fun json(s: String) = TvRelay.Reply(200, "application/json", s.toByteArray())

    private fun readHead(input: BufferedInputStream): String? {
        val buf = StringBuilder()
        while (buf.length < 16 * 1024) {
            val b = input.read()
            if (b < 0) return null
            buf.append(b.toChar())
            if (buf.endsWith("\r\n\r\n")) return buf.substring(0, buf.length - 4)
        }
        return null
    }

    companion object {
        const val TAG = "RemoteDeskTv"
        const val TRANSACTION_GET_ENDPOINT = IBinder.FIRST_CALL_TRANSACTION
    }
}
