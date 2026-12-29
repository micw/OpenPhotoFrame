package io.github.micw.openphotoframe

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Handles screen control via Flutter Method Channel.
 * 
 * Provides functionality to:
 * - Turn screen off using Device Admin lockNow()
 * - Schedule wake-up using AlarmManager
 * - Wake screen using WakeLock with ACQUIRE_CAUSES_WAKEUP
 */
class ScreenControlHandler(private val context: Context) {
    companion object {
        private const val TAG = "ScreenControlHandler"
        private const val CHANNEL = "io.github.micw.openphotoframe/screen_control"
        private const val WAKE_ACTION = "io.github.micw.openphotoframe.WAKE_SCREEN"
        private const val WAKE_LOCK_TAG = "OpenPhotoFrame:WakeUp"
    }

    private val wakeSchedule = WakeSchedule.from(context)

    private val devicePolicyManager: DevicePolicyManager by lazy {
        context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
    }

    private val powerManager: PowerManager by lazy {
        context.getSystemService(Context.POWER_SERVICE) as PowerManager
    }

    private val alarmManager: AlarmManager by lazy {
        context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
    }

    private val adminComponent: ComponentName by lazy {
        ComponentName(context, ScreenAdminReceiver::class.java)
    }

    fun configureChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isDeviceAdminEnabled" -> {
                    result.success(isDeviceAdminEnabled())
                }
                "requestDeviceAdmin" -> {
                    requestDeviceAdmin()
                    result.success(null)
                }
                "openDeviceAdminSettings" -> {
                    openDeviceAdminSettings()
                    result.success(null)
                }
                "turnScreenOff" -> {
                    val success = turnScreenOff()
                    result.success(success)
                }
                "scheduleWakeUp" -> {
                    val wakeTimeMillis = call.argument<Long>("wakeTimeMillis")
                    if (wakeTimeMillis != null) {
                        result.success(scheduleWakeUp(wakeTimeMillis))
                    } else {
                        result.error("INVALID_ARGUMENT", "wakeTimeMillis is required", null)
                    }
                }
                "cancelScheduledWakeUp" -> {
                    result.success(cancelScheduledWakeUp())
                }
                "wakeScreenNow" -> {
                    wakeScreenNow()
                    result.success(true)
                }
                "isScreenOn" -> {
                    result.success(powerManager.isInteractive)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    /**
     * Check if Device Admin is enabled for this app.
     */
    fun isDeviceAdminEnabled(): Boolean {
        return devicePolicyManager.isAdminActive(adminComponent)
    }

    /**
     * Launch the Device Admin settings to request admin privileges.
     */
    private fun requestDeviceAdmin() {
        val intent = Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN).apply {
            putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, adminComponent)
            putExtra(
                DevicePolicyManager.EXTRA_ADD_EXPLANATION,
                "Open Photo Frame needs Device Admin permission to turn off the screen at night and wake it up in the morning."
            )
            // Note: Do NOT add FLAG_ACTIVITY_NEW_TASK - DeviceAdminAdd rejects it
        }
        
        // Start from activity context if available
        if (context is android.app.Activity) {
            context.startActivity(intent)
        } else {
            // Fallback with NEW_TASK flag (may not work on all devices)
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        }
    }

    /**
     * Open the Device Admin settings where the user can disable this app.
     * Useful for uninstalling the app.
     */
    private fun openDeviceAdminSettings() {
        try {
            // Try to open Device Admin settings directly
            val intent = Intent().apply {
                component = ComponentName("com.android.settings", "com.android.settings.DeviceAdminSettings")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
        } catch (e: Exception) {
            // Fallback to general Security settings if direct access fails
            Log.w(TAG, "Could not open Device Admin settings directly, falling back to Security settings", e)
            val intent = Intent(android.provider.Settings.ACTION_SECURITY_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
        }
    }

    /**
     * Turn off the screen using lockNow().
     * Requires Device Admin to be enabled.
     */
    fun turnScreenOff(): Boolean {
        if (!wakeSchedule.consumeForLock()) return false
        val locked = try {
            if (isDeviceAdminEnabled()) {
                Log.d(TAG, "Turning screen off via lockNow()")
                devicePolicyManager.lockNow()
                true
            } else {
                Log.w(TAG, "Device Admin not enabled, cannot turn screen off")
                false
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to turn screen off: ${e.message}")
            false
        }
        if (!locked) cancelScheduledWakeUp()
        return locked
    }

    private fun wakeIntent(): PendingIntent = PendingIntent.getBroadcast(
        context,
        0,
        Intent(context, WakeReceiver::class.java).setAction(WAKE_ACTION),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    fun scheduleWakeUp(wakeTimeMillis: Long): Boolean = wakeSchedule.schedule(wakeTimeMillis) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarmManager.canScheduleExactAlarms()) {
                return@schedule false
            }
            // The same PendingIntent replaces the alarm without first cancelling it.
            val pendingIntent = wakeIntent()
            alarmManager.setAlarmClock(
                AlarmManager.AlarmClockInfo(wakeTimeMillis, pendingIntent),
                pendingIntent
            )
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to schedule wake-up", e)
            false
        }
    }

    fun cancelScheduledWakeUp(): Boolean {
        wakeSchedule.clear()
        return try {
            alarmManager.cancel(wakeIntent())
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to cancel wake-up", e)
            false
        }
    }

    /**
     * Wake up the screen immediately.
     */
    fun wakeScreenNow() {
        Log.d(TAG, "Waking screen now")
        
        @Suppress("DEPRECATION")
        val wakeLock = powerManager.newWakeLock(
            PowerManager.SCREEN_BRIGHT_WAKE_LOCK or 
            PowerManager.ACQUIRE_CAUSES_WAKEUP or 
            PowerManager.ON_AFTER_RELEASE,
            WAKE_LOCK_TAG
        )
        
        wakeLock.acquire(3000) // Hold for 3 seconds, then release
    }
}
