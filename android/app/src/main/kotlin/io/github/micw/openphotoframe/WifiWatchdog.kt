package io.github.micw.openphotoframe

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log

/**
 * Brings Wi-Fi back by itself. If the frame has had no Wi-Fi connection for
 * [minutes] while the slideshow is on screen, Wi-Fi is switched off and on
 * again (or switched on, if it was off). Saved networks are kept, so the frame
 * rejoins its own network. Time spent in Settings (for example while someone
 * picks a new network) does not count. Allowed because the app is Device Owner;
 * without that the call is refused and nothing happens.
 *
 * Minutes can be changed with: settings put global frame_wifi_watch_minutes N
 */
object WifiWatchdog {
    private const val TAG = "WifiWatchdog"
    private const val DEFAULT_MINUTES = 15
    private const val TICK_MS = 60_000L
    private var started = false
    private var offlineTicks = 0
    private var attempts = 0
    private val handler = Handler(Looper.getMainLooper())

    fun start(context: Context) {
        if (started) return
        started = true
        val app = context.applicationContext
        handler.postDelayed(object : Runnable {
            override fun run() {
                try { tick(app) } catch (e: Throwable) { Log.w(TAG, "tick failed: ${e.message}") }
                handler.postDelayed(this, TICK_MS)
            }
        }, TICK_MS)
        Log.i(TAG, "Started, threshold ${minutes(app)} min")
    }

    private fun minutes(ctx: Context): Int =
        Settings.Global.getString(ctx.contentResolver, "frame_wifi_watch_minutes")?.toIntOrNull()
            ?.coerceIn(1, 240) ?: DEFAULT_MINUTES

    private fun onWifi(ctx: Context): Boolean {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        for (n in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return true
        }
        return false
    }

    private fun tick(ctx: Context) {
        if (onWifi(ctx)) {
            if (offlineTicks > 0) Log.i(TAG, "Wi-Fi back after ${offlineTicks} min")
            offlineTicks = 0
            attempts = 0
            return
        }
        // Only count while the slideshow is showing, never while someone is in Settings
        if (!MainActivity.isRunning) return
        offlineTicks++
        val limit = minutes(ctx) * (1 + attempts) // wait longer after each try
        if (offlineTicks < limit) return
        val wm = ctx.getSystemService(Context.WIFI_SERVICE) as WifiManager
        @Suppress("DEPRECATION")
        if (wm.isWifiEnabled) {
            Log.i(TAG, "No Wi-Fi for $offlineTicks min: switching Wi-Fi off and on")
            @Suppress("DEPRECATION")
            val off = wm.setWifiEnabled(false)
            handler.postDelayed({
                @Suppress("DEPRECATION")
                val on = wm.setWifiEnabled(true)
                Log.i(TAG, "Wi-Fi restarted (off=$off on=$on)")
            }, 5_000L)
        } else {
            @Suppress("DEPRECATION")
            val on = wm.setWifiEnabled(true)
            Log.i(TAG, "Wi-Fi was off for $offlineTicks min: switched on ($on)")
        }
        attempts = (attempts + 1).coerceAtMost(8)
        offlineTicks = 0
    }
}
