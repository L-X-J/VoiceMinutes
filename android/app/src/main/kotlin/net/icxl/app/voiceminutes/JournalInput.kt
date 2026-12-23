package net.icxl.app.voiceminutes

import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Bundle
import android.os.Looper
import java.io.ByteArrayOutputStream

// Only RAM until the shared speech detector accepts a segment. If Flutter
// disappears, stop capturing instead of growing a queue or saving raw audio.
internal class JournalInput : LocationListener {
    private val pcm = ByteArrayOutputStream()
    private var start = 0L
    private var epoch = 0
    private var manager: LocationManager? = null
    private var provider = LocationManager.NETWORK_PROVIDER
    @Volatile private var fix: Location? = null

    companion object {
        private const val INTERVAL = 120_000L
        fun availableProvider(context: Context): String? = runCatching {
            val service = context.getSystemService(LocationManager::class.java) ?: return null
            when {
                Build.VERSION.SDK_INT >= 31 && service.isProviderEnabled(LocationManager.FUSED_PROVIDER) ->
                    LocationManager.FUSED_PROVIDER
                service.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
                else -> null
            }
        }.getOrNull()
    }

    fun enableLocation(context: Context, source: String) {
        provider = source
        manager = context.getSystemService(LocationManager::class.java)
    }

    @Suppress("DEPRECATION")
    @android.annotation.SuppressLint("MissingPermission")
    fun locate(context: Context) {
        val service = manager ?: return
        runCatching {
            // A distance threshold can expire the fix while the user is
            // stationary. Refresh infrequently without requiring movement.
            if (Build.VERSION.SDK_INT >= 31) {
                val request = LocationRequest.Builder(INTERVAL)
                    .setQuality(LocationRequest.QUALITY_LOW_POWER)
                    .setMinUpdateIntervalMillis(INTERVAL)
                    .build()
                service.requestLocationUpdates(provider, request, context.mainExecutor, this)
            } else {
                service.requestLocationUpdates(provider, INTERVAL, 0f, this, Looper.getMainLooper())
            }
            service.getLastKnownLocation(provider)?.let(::onLocationChanged)
        }
    }

    override fun onLocationChanged(location: Location) { fix = location }
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) { fix = null }
    @Deprecated("Legacy Android callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    fun stopLocation() {
        runCatching { manager?.removeUpdates(this) }
        fix = null
    }

    @Synchronized fun append(bytes: ByteArray, length: Int) {
        if (pcm.size() + length > 30_000 * BYTES_MS) throw AudioProblem("长录音处理超时，已停止麦克风")
        if (pcm.size() == 0) start = System.currentTimeMillis() - length / BYTES_MS
        pcm.write(bytes, 0, length)
    }

    // Do not combine samples across a pause, even a quick notification action.
    private var tail: Map<String, Any?>? = null
    @Synchronized fun pause() {
        if (pcm.size() > 0) {
            if (tail != null) throw AudioProblem("长录音处理超时，已停止麦克风")
            tail = take()
        }
        epoch++
    }

    private fun take(): Map<String, Any?> {
        val location = fix?.takeIf { System.currentTimeMillis() - it.time in 0L..300_000L }
        val data = mapOf("pcm" to pcm.toByteArray(), "start" to start, "epoch" to epoch,
            "lat" to location?.latitude, "lon" to location?.longitude)
        pcm.reset()
        return data
    }

    @Synchronized fun drain(): List<Map<String, Any?>> {
        val result = listOfNotNull(tail, take())
        tail = null
        return result
    }
}
