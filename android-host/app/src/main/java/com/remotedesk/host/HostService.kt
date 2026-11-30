package com.remotedesk.host

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log

/**
 * Keeps hosting alive in the background: holds the screen-capture permission,
 * the TLS server and the network advertisement. Shows a notification while running.
 */
class HostService : Service(), HostServer.MediaSources {
    companion object {
        const val ACTION_START = "start"
        const val ACTION_STOP = "stop"
        const val EXTRA_CODE = "code"
        const val EXTRA_DATA = "data"
        private const val CHANNEL = "hosting"
        private const val NOTIFICATION_ID = 1

        @Volatile var instance: HostService? = null
            private set
    }

    private var projection: MediaProjection? = null
    private var _encoder: ScreenEncoder? = null
    private var _audio: AudioCapture? = null
    lateinit var devices: DeviceStore
        private set
    var server: HostServer? = null
        private set
    private var nsdListener: NsdManager.RegistrationListener? = null

    override val encoder: ScreenEncoder get() = _encoder!!
    override val audio: AudioCapture get() = _audio!!

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        devices = DeviceStore(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START -> {
                if (projection != null) return START_NOT_STICKY
                startForeground(NOTIFICATION_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)

                val code = intent.getIntExtra(EXTRA_CODE, 0)
                @Suppress("DEPRECATION")
                val data: Intent? = intent.getParcelableExtra(EXTRA_DATA)
                val mpm = getSystemService(MediaProjectionManager::class.java)
                val p = data?.let { mpm.getMediaProjection(code, it) }
                if (p == null) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                p.registerCallback(object : MediaProjection.Callback() {
                    override fun onStop() {
                        Log.i(TAG, "Projection stopped")
                        stopSelf()
                    }
                }, Handler(Looper.getMainLooper()))

                projection = p
                _encoder = ScreenEncoder(this, p)
                _audio = AudioCapture(p)
                instance = this

                // With a VPN on, keep our traffic on the home network so the iPhone can reach us.
                HomeNetwork.bindProcess(this)
                AdbBridge.reconnectIfSetUp(this)
                val s = HostServer(this, devices) { if (projection != null) this else null }
                try {
                    s.start()
                    server = s
                    advertise()
                } catch (e: Exception) {
                    Log.e(TAG, "Server failed", e)
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun advertise() {
        val info = NsdServiceInfo().apply {
            serviceName = HostIdentity.hostName(this@HostService).replace(Regex("[^A-Za-z0-9 -]"), "").ifBlank { "RemoteDesk" }
            serviceType = BONJOUR_TYPE
            port = PORT
            setAttribute("id", HostIdentity.hostId)
            setAttribute("name", HostIdentity.hostName(this@HostService))
            setAttribute("kind", "android")
            setAttribute("v", PROTOCOL_VERSION.toString())
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(s: NsdServiceInfo) { Log.i(TAG, "Advertised as ${s.serviceName}") }
            override fun onRegistrationFailed(s: NsdServiceInfo, errorCode: Int) { Log.w(TAG, "NSD failed $errorCode") }
            override fun onServiceUnregistered(s: NsdServiceInfo) {}
            override fun onUnregistrationFailed(s: NsdServiceInfo, errorCode: Int) {}
        }
        getSystemService(NsdManager::class.java).registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
        nsdListener = listener
    }

    private fun notification(): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Hosting", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, HostService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL)
            .setContentTitle("Remote Desk is hosting")
            .setContentText("Your paired iPhone can view this screen.")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Stop", stop).build())
            .setOngoing(true)
            .build()
    }

    override fun onDestroy() {
        instance = null
        server?.stop()
        server = null
        nsdListener?.let { try { getSystemService(NsdManager::class.java).unregisterService(it) } catch (_: Exception) {} }
        _encoder?.release()
        _audio?.stop()
        projection?.stop()
        projection = null
        super.onDestroy()
    }
}

fun Context.isHosting(): Boolean = HostService.instance != null
