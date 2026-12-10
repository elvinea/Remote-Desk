package com.remotedesk.host

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.net.Inet4Address
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.Date
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.security.auth.x500.X500Principal

const val TAG = "RemoteDesk"
const val PROTOCOL_VERSION = 2
const val PORT = 47800
const val BONJOUR_TYPE = "_remotedesk._tcp"

/**
 * The box's long-lived TLS identity: an EC key + self-signed certificate kept in the
 * Android Keystore. The iPhone pins the certificate's SHA-256 fingerprint at pairing.
 */
object HostIdentity {
    private const val ALIAS = "remotedesk-host"

    val certificate: X509Certificate by lazy { ensure(); keyStore().getCertificate(ALIAS) as X509Certificate }
    val fingerprint: String by lazy { sha256Hex(certificate.encoded) }
    val hostId: String get() = fingerprint.take(16)

    fun hostName(context: Context): String =
        Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
            ?.takeIf { it.isNotBlank() } ?: "${Build.MANUFACTURER} ${Build.MODEL}".trim()

    fun sslContext(): SSLContext {
        ensure()
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        kmf.init(keyStore(), null)
        return SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, null, SecureRandom()) }
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun ensure() {
        if (keyStore().containsAlias(ALIAS)) return
        val gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
        val now = Date()
        gen.initialize(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY)
                .setDigests(KeyProperties.DIGEST_NONE, KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA384, KeyProperties.DIGEST_SHA512)
                .setCertificateSubject(X500Principal("CN=RemoteDesk Host"))
                .setCertificateSerialNumber(BigInteger.valueOf(System.currentTimeMillis()))
                .setCertificateNotBefore(Date(now.time - 86_400_000L))
                .setCertificateNotAfter(Date(now.time + 20L * 365 * 86_400_000L))
                .build()
        )
        gen.generateKeyPair()
        Log.i(TAG, "Created host identity")
    }
}

fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

/** Paired devices; only a hash of each device's token is stored. */
class DeviceStore(context: Context) {
    data class Device(val id: String, val name: String, val tokenHash: String, val pairedAt: Long)

    private val prefs = context.getSharedPreferences("devices", Context.MODE_PRIVATE)

    @Synchronized
    fun all(): List<Device> {
        val arr = JSONArray(prefs.getString("list", "[]"))
        return (0 until arr.length()).map {
            val o = arr.getJSONObject(it)
            Device(o.getString("id"), o.getString("name"), o.getString("tokenHash"), o.optLong("pairedAt"))
        }
    }

    @Synchronized
    fun add(id: String, name: String, token: String) {
        val list = all().filter { it.id != id } + Device(id, name, sha256Hex(token.toByteArray()), System.currentTimeMillis())
        save(list)
    }

    @Synchronized
    fun remove(id: String) = save(all().filter { it.id != id })

    @Synchronized
    fun verify(id: String, token: String): Device? {
        val d = all().firstOrNull { it.id == id } ?: return null
        val ok = MessageDigest.isEqual(d.tokenHash.toByteArray(), sha256Hex(token.toByteArray()).toByteArray())
        return if (ok) d else null
    }

    private fun save(list: List<Device>) {
        val arr = JSONArray()
        list.forEach { arr.put(JSONObject().put("id", it.id).put("name", it.name).put("tokenHash", it.tokenHash).put("pairedAt", it.pairedAt)) }
        prefs.edit().putString("list", arr.toString()).apply()
    }
}

/** A 6-digit pairing code: 2 minutes, single use, cancelled after 5 wrong tries. */
class PairingSession {
    val code: String = "%06d".format(SecureRandom().nextInt(1_000_000))
    val expiresAt: Long = System.currentTimeMillis() + 120_000
    @Volatile var used = false; private set
    @Volatile var cancelled = false; private set
    private var attempts = 0

    val active: Boolean get() = !used && !cancelled && System.currentTimeMillis() < expiresAt

    @Synchronized
    fun tryUse(candidate: String): Boolean {
        if (!active) return false
        if (MessageDigest.isEqual(candidate.toByteArray(), code.toByteArray())) {
            used = true
            return true
        }
        if (++attempts >= 5) cancelled = true
        return false
    }

    fun cancel() { cancelled = true }
}

/** Frames: 4-byte big-endian length, 1-byte kind, payload. Same as the Windows host. */
object Frames {
    const val JSON: Int = 0
    const val VIDEO: Int = 1
    const val AUDIO: Int = 2
    const val INPUT: Int = 3
    const val TV: Int = 4
    private const val MAX_INCOMING = 64 * 1024

    class Frame(val kind: Int, val body: ByteArray)

    fun read(input: DataInputStream): Frame? {
        val length = try { input.readInt() } catch (e: EOFException) { return null }
        if (length < 1 || length > MAX_INCOMING) throw IllegalStateException("Bad frame length $length")
        val kind = input.readUnsignedByte()
        val body = ByteArray(length - 1)
        input.readFully(body)
        return Frame(kind, body)
    }

    /** Callers must hold the stream's lock. */
    fun write(out: DataOutputStream, kind: Int, prefix: ByteArray?, payload: ByteArray, offset: Int = 0, count: Int = payload.size) {
        out.writeInt(1 + (prefix?.size ?: 0) + count)
        out.writeByte(kind)
        if (prefix != null) out.write(prefix)
        out.write(payload, offset, count)
        out.flush()
    }

    fun json(body: ByteArray): JSONObject = JSONObject(String(body, Charsets.UTF_8))
}

/**
 * The home network (Wi-Fi or Ethernet), ignoring any VPN.
 * With a VPN on, the "active" network is the VPN, which the iPhone can't reach.
 */
object HomeNetwork {
    fun find(context: Context): Network? {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION")
        val candidates = cm.allNetworks.filter { n ->
            val caps = cm.getNetworkCapabilities(n) ?: return@filter false
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        }
        // Prefer Ethernet, then Wi-Fi.
        return candidates.sortedByDescending {
            cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true
        }.firstOrNull()
    }

    /** IPv4 address on the home network, e.g. 192.168.1.40. */
    fun address(context: Context): String? {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val network = find(context) ?: cm.activeNetwork ?: return null
        return cm.getLinkProperties(network)?.linkAddresses?.map { it.address }
            ?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress }?.hostAddress
    }

    /** Make this app's connections use the home network, even with a VPN on. */
    fun bindProcess(context: Context) {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val network = find(context) ?: return
        val ok = cm.bindProcessToNetwork(network)
        Log.i(TAG, "Bound to home network: $ok")
    }
}
