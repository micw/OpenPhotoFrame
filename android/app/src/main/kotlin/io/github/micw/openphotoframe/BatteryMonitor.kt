package io.github.micw.openphotoframe

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/** Only the running Flutter engine can listen. No manifest receiver or wake-up. */
internal class BatteryMonitor(private val context: Context, messenger: BinaryMessenger) :
    EventChannel.StreamHandler {
    private val channel = EventChannel(messenger, "io.github.micw.openphotoframe/battery")
    private var receiver: BroadcastReceiver? = null

    init {
        channel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val listener = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                val plugged = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, -1)
                val present = intent.getBooleanExtra(BatteryManager.EXTRA_PRESENT, true)
                events.success(mapOf(
                    "percent" to if (present && scale > 0 && level in 0..scale) 100.0 * level / scale else null,
                    // A weak charger may supply power even when the battery is discharging.
                    "plugged" to if (plugged >= 0) (plugged != 0) else null,
                ))
            }
        }
        // This system-only broadcast also delivers the sticky snapshot to onReceive.
        val sticky = context.registerReceiver(listener, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        receiver = listener
        if (sticky == null) events.success(null)
    }

    override fun onCancel(arguments: Any?) {
        receiver?.let { context.unregisterReceiver(it) }
        receiver = null
    }

    fun dispose() {
        onCancel(null)
        channel.setStreamHandler(null)
    }
}
