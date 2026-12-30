package io.github.micw.openphotoframe

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WakeScheduleTest {
    private var now = 100L
    private var stored = 0L
    private fun newInstance() = WakeSchedule({ stored }, { stored = it }, { now })
    private val schedule = newInstance()

    @Test
    fun failedOrNonFutureScheduleCannotAuthorizeLockOrBlockRecovery() {
        assertFalse(schedule.schedule(now) { error("Must not set a past alarm") })
        assertFalse(schedule.schedule(200L) { false })
        assertFalse(schedule.consumeForLock())
        assertTrue(schedule.shouldRestart(activityRunning = false, interactive = true))
    }

    @Test
    fun failedReplacementPreservesMorningGuardButCannotAuthorizeAnotherLock() {
        assertTrue(schedule.schedule(200L) { true })
        assertFalse(schedule.schedule(300L) { false })
        assertFalse(schedule.consumeForLock())
        assertEquals(200L, stored)
        assertFalse(newInstance().shouldRestart(activityRunning = false, interactive = true))
    }

    @Test
    fun onlyArmingHandlerMayLockOnceButRestartGuardSurvivesProcessDeath() {
        assertTrue(schedule.schedule(200L) { true })
        assertFalse(newInstance().consumeForLock())
        assertTrue(schedule.consumeForLock())
        assertFalse(schedule.consumeForLock())
        val restarted = newInstance()
        assertFalse(restarted.shouldRestart(activityRunning = false, interactive = true))
        now = 200L
        assertTrue(restarted.shouldRestart(activityRunning = false, interactive = true))
    }

    @Test
    fun onlyMorningDeliveryClearsTheRestartGuardAfterRearming() {
        assertTrue(schedule.schedule(200L) { true })
        assertTrue(schedule.schedule(300L) { true })
        now = 200L
        assertFalse(newInstance().onAlarmReceived())
        assertEquals(300L, stored)
        now = 300L
        assertTrue(newInstance().onAlarmReceived())
        assertEquals(0L, stored)
        assertTrue(schedule.shouldRestart(activityRunning = false, interactive = true))
    }

    @Test
    fun cancelledOrExpiredAlarmCannotAuthorizeLock() {
        assertTrue(schedule.schedule(200L) { true })
        newInstance().clear()
        assertFalse(schedule.consumeForLock())
        assertTrue(schedule.shouldRestart(activityRunning = false, interactive = true))
        assertTrue(schedule.schedule(200L) { true })
        now = 200L
        assertFalse(schedule.consumeForLock())
    }

    @Test
    fun withoutAnAlarmOnlyRecoverMissingActivityOnInteractiveDisplay() {
        assertFalse(schedule.shouldRestart(activityRunning = false, interactive = false))
        assertFalse(schedule.shouldRestart(activityRunning = true, interactive = true))
        assertTrue(schedule.shouldRestart(activityRunning = false, interactive = true))
    }
}
