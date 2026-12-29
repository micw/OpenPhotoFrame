package io.github.micw.openphotoframe

import android.content.Context

/** The restart guard survives process death, but permission to lock is single-use. */
internal class WakeSchedule(
    private val readWakeTime: () -> Long,
    private val writeWakeTime: (Long) -> Unit,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private var armedForLock = 0L

    fun schedule(wakeTime: Long, setAlarm: () -> Boolean): Boolean {
        armedForLock = 0L
        if (wakeTime <= now()) return false
        // A failed replacement must not discard the previous morning alarm or its guard.
        if (!setAlarm()) return false
        writeWakeTime(wakeTime)
        armedForLock = wakeTime
        return true
    }

    fun consumeForLock(): Boolean {
        val wakeTime = armedForLock
        armedForLock = 0L
        return wakeTime > now() && wakeTime == readWakeTime()
    }

    fun clear() {
        armedForLock = 0L
        writeWakeTime(0L)
    }

    fun onAlarmReceived(): Boolean {
        // An older delivery must not bypass a replacement alarm. Accept pre-upgrade
        // alarms too: they have no persisted deadline.
        if (isPending()) return false
        clear()
        return true
    }

    private fun isPending(): Boolean = readWakeTime() > now()

    fun shouldRestart(activityRunning: Boolean, interactive: Boolean): Boolean =
        !activityRunning && interactive && !isPending()

    companion object {
        fun from(context: Context): WakeSchedule {
            val prefs = context.getSharedPreferences("wake_schedule", Context.MODE_PRIVATE)
            return WakeSchedule(
                readWakeTime = { prefs.getLong("wakeTimeMillis", 0L) },
                writeWakeTime = { prefs.edit().putLong("wakeTimeMillis", it).apply() },
            )
        }
    }
}
