package com.remotedesk.host

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/**
 * Same protocol as the Windows host: TLS, first message "pair" or "hello",
 * then JSON control + video/audio frames out, input frames in.
 */
class HostServer(
    private val context: Context,
    private val devices: DeviceStore,
    private val media: () -> MediaSources?,
) {
    interface MediaSources {
        val encoder: ScreenEncoder
        val audio: AudioCapture
    }

    @Volatile var pairing: PairingSession? = null
    var onPaired: ((String) -> Unit)? = null
    var onSessionsChanged: (() -> Unit)? = null

    private var server: ServerSocket? = null
    private val sessions = CopyOnWriteArrayList<Session>()
    private val failures = ConcurrentHashMap<InetAddress, Pair<Int, Long>>()
    private val tvPool = java.util.concurrent.Executors.newFixedThreadPool(4)
    @Volatile private var running = false

    val connectedNames: List<String> get() = sessions.map { it.deviceName }

    fun start() {
        val s = HostIdentity.sslContext().serverSocketFactory.createServerSocket(PORT) as SSLServerSocket
        s.reuseAddress = true
        server = s
        running = true
        Thread({ acceptLoop(s) }, "remotedesk-accept").start()
        Log.i(TAG, "Listening on $PORT")
    }

    fun stop() {
        running = false
        sessions.forEach { it.close() }
        try { server?.close() } catch (_: Exception) {}
    }

    fun disconnectAll() = sessions.forEach { it.close() }

    fun disconnect(deviceId: String) = sessions.filter { it.deviceId == deviceId }.forEach { it.close() }

    private fun acceptLoop(s: ServerSocket) {
        while (running) {
            val socket = try { s.accept() } catch (e: Exception) { if (running) Log.w(TAG, "accept: $e"); continue }
            Thread({ handle(socket as SSLSocket) }, "remotedesk-client").start()
        }
    }

    private fun handle(socket: SSLSocket) {
        val remote = socket.inetAddress
        if (isBlocked(remote)) { socket.close(); return }
        try {
            socket.tcpNoDelay = true
            socket.soTimeout = 10_000
            socket.startHandshake()
            val input = DataInputStream(BufferedInputStream(socket.getInputStream()))
            val output = DataOutputStream(BufferedOutputStream(socket.getOutputStream(), 64 * 1024))

            val first = Frames.read(input) ?: return
            if (first.kind != Frames.JSON) { recordFailure(remote); return }
            val msg = Frames.json(first.body)
            val (deviceId, deviceName) = authenticate(msg, output, remote) ?: return

            socket.soTimeout = 0
            val session = Session(deviceId, deviceName, socket, input, output)
            sessions.add(session)
            onSessionsChanged?.invoke()
            Log.i(TAG, "Session started: $deviceName")
            try {
                session.run()
            } finally {
                session.close()
                sessions.remove(session)
                onSessionsChanged?.invoke()
                Log.i(TAG, "Session ended: $deviceName")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Client $remote: $e")
        } finally {
            try { socket.close() } catch (_: Exception) {}
        }
    }

    private fun authenticate(msg: JSONObject, out: DataOutputStream, remote: InetAddress): Pair<String, String>? {
        val deviceId = msg.optString("deviceId")
        val token = msg.optString("token")
        if (deviceId.isBlank() || token.length < 32) { recordFailure(remote); return null }

        when (msg.optString("type")) {
            "pair" -> {
                val name = msg.optString("deviceName", "iPhone").take(64).ifBlank { "iPhone" }
                val p = pairing
                if (p == null || !p.tryUse(msg.optString("code"))) {
                    recordFailure(remote)
                    sendJson(out, JSONObject().put("type", "error").put("reason", if (p?.active == true) "wrong-code" else "pairing-closed"))
                    return null
                }
                devices.add(deviceId, name, token)
                onPaired?.invoke(name)
                sendJson(out, welcome("pairOk"))
                return deviceId to name
            }
            "hello" -> {
                val d = devices.verify(deviceId, token)
                if (d == null) {
                    recordFailure(remote)
                    sendJson(out, JSONObject().put("type", "error").put("reason", "not-paired"))
                    return null
                }
                sendJson(out, welcome("welcome"))
                return d.id to d.name
            }
            else -> { recordFailure(remote); return null }
        }
    }

    private fun welcome(type: String) = JSONObject()
        .put("type", type)
        .put("v", PROTOCOL_VERSION)
        .put("hostId", HostIdentity.hostId)
        .put("hostName", HostIdentity.hostName(context))
        .put("hostKind", "android")
        .put("hostVersion", BuildConfigVersion.NAME)

    private fun sendJson(out: DataOutputStream, o: JSONObject) {
        synchronized(out) { Frames.write(out, Frames.JSON, null, o.toString().toByteArray()) }
    }

    private fun isBlocked(ip: InetAddress): Boolean = (failures[ip]?.second ?: 0L) > System.currentTimeMillis()

    private fun recordFailure(ip: InetAddress) {
        val (count, until) = failures[ip] ?: (0 to 0L)
        failures[ip] = if (count + 1 >= 5) 0 to System.currentTimeMillis() + 60_000 else (count + 1) to until
    }

    /** One connected, paired device. */
    inner class Session(
        val deviceId: String,
        val deviceName: String,
        private val socket: Socket,
        private val input: DataInputStream,
        private val output: DataOutputStream,
    ) {
        private val videoQueue = ArrayBlockingQueue<Pair<ByteArray, Boolean>>(4)
        @Volatile private var waitForKey = true
        @Volatile private var closed = false
        @Volatile private var streaming = false
        @Volatile private var sendingAudio = false
        private var inputNoticeSent = false
        private val keyFlag = byteArrayOf(1)
        private val deltaFlag = byteArrayOf(0)
        private val pcmFormat = byteArrayOf(1)

        private val sender = Thread({
            try {
                while (!closed) {
                    val (au, key) = videoQueue.poll(500, TimeUnit.MILLISECONDS) ?: continue
                    synchronized(output) { Frames.write(output, Frames.VIDEO, if (key) keyFlag else deltaFlag, au) }
                }
            } catch (_: Exception) {
                close()
            }
        }, "remotedesk-video-send")

        fun run() {
            sender.start()
            while (!closed) {
                val frame = Frames.read(input) ?: return
                when (frame.kind) {
                    Frames.INPUT -> handleInput(frame.body)
                    Frames.JSON -> handleJson(Frames.json(frame.body))
                }
            }
        }

        private fun handleJson(msg: JSONObject) {
            when (msg.optString("type")) {
                "ping" -> send(JSONObject().put("type", "pong").put("t", msg.opt("t")))
                "startVideo" -> startVideo(msg.optInt("maxHeight", 1080), msg.optInt("fps", 60), msg.optInt("bitrateKbps", 12000))
                "stopVideo" -> stopVideo()
                "startAudio" -> startAudio()
                "stopAudio" -> stopAudio()
                "bye" -> close()
                "tvInfo" -> tv { send(TvBridge.info(context)) }
                "tvList" -> tv { send(TvBridge.list(context)) }
                "tvGet" -> {
                    val rid = msg.optInt("rid")
                    val path = msg.optString("path")
                    tv { sendTv(rid, TvBridge.get(context, path)) }
                }
                "tvStop" -> tv { TvBridge.stop(context) }
            }
        }

        /** TV work does network calls, so it runs off the reading thread. */
        private fun tv(work: () -> Unit) {
            tvPool.execute {
                if (closed) return@execute
                try {
                    work()
                } catch (e: Exception) {
                    Log.w(TAG, "TV: $e")
                    send(JSONObject().put("type", "tvError").put("reason", e.message ?: "Something went wrong on the box."))
                }
            }
        }

        /** Kind 4: [u32 request id][u16 status][u8 type length][content type][body]. */
        private fun sendTv(rid: Int, r: TvBridge.Reply) {
            val type = r.contentType.toByteArray().take(255).toByteArray()
            val prefix = java.nio.ByteBuffer.allocate(7 + type.size)
                .putInt(rid).putShort(r.status.toShort()).put(type.size.toByte()).put(type).array()
            try {
                synchronized(output) { Frames.write(output, Frames.TV, prefix, r.body) }
            } catch (_: Exception) {
                close()
            }
        }

        private fun handleInput(body: ByteArray) {
            val service = InputService.instance
            if (service == null) {
                if (!inputNoticeSent) {
                    inputNoticeSent = true
                    send(JSONObject().put("type", "notice").put("reason",
                        "To control this box, open Remote Desk Host on it and turn on \"Remote Desk control\" in Accessibility settings."))
                }
                return
            }
            service.handle(body)
        }

        private fun startVideo(maxHeight: Int, fps: Int, kbps: Int) {
            val m = media() ?: run {
                send(JSONObject().put("type", "videoError").put("reason", "Screen sharing isn't running on the box. Open Remote Desk Host there and tap Start hosting."))
                return
            }
            // One viewer at a time.
            sessions.filter { it !== this }.forEach { it.stopVideo(); it.stopAudio() }
            try {
                waitForKey = true
                videoQueue.clear()
                m.encoder.onFrame = { au, key -> offer(au, key) }
                m.encoder.start(maxHeight.coerceIn(360, 2160), fps.coerceIn(15, 60), kbps.coerceIn(1000, 40000))
                streaming = true
                send(JSONObject()
                    .put("type", "videoStarted")
                    .put("encoder", "MediaCodec")
                    .put("capture", "MediaProjection")
                    .put("screen", 0)
                    .put("screens", JSONArray().put(JSONObject()
                        .put("index", 0).put("name", "Screen")
                        .put("width", m.encoder.width).put("height", m.encoder.height).put("primary", true))))
            } catch (e: Exception) {
                Log.e(TAG, "Video start failed", e)
                send(JSONObject().put("type", "videoError").put("reason", "The box's video encoder failed to start (${e.message})."))
            }
        }

        private fun offer(au: ByteArray, key: Boolean) {
            if (waitForKey && !key) return
            if (videoQueue.offer(au to key)) {
                waitForKey = false
            } else {
                waitForKey = true // network behind: skip to the next keyframe
                media()?.encoder?.requestKeyframe()
            }
        }

        fun stopVideo() {
            if (!streaming) return
            streaming = false
            media()?.encoder?.let {
                it.onFrame = null
                it.stop()
            }
        }

        private fun startAudio() {
            val m = media() ?: return
            m.audio.onPcm = { pcm ->
                if (sendingAudio) {
                    try { synchronized(output) { Frames.write(output, Frames.AUDIO, pcmFormat, pcm) } } catch (_: Exception) { close() }
                }
            }
            sendingAudio = m.audio.start()
            if (!sendingAudio) send(JSONObject().put("type", "audioError").put("reason", "Couldn't capture the box's sound."))
        }

        fun stopAudio() {
            if (!sendingAudio) return
            sendingAudio = false
            media()?.audio?.let {
                it.onPcm = null
                it.stop()
            }
        }

        private fun send(o: JSONObject) {
            try { sendJson(output, o) } catch (_: Exception) { close() }
        }

        fun close() {
            if (closed) return
            closed = true
            stopVideo()
            stopAudio()
            InputService.instance?.releaseAll()
            try { socket.close() } catch (_: Exception) {}
        }
    }
}

object BuildConfigVersion {
    const val NAME = "0.8.2"
}
