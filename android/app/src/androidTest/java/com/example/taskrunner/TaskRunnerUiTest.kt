package com.example.taskrunner

import android.graphics.Bitmap
import android.util.Log
import androidx.test.core.app.ActivityScenario
import androidx.test.espresso.Espresso.onView
import androidx.test.espresso.action.ViewActions.scrollTo
import androidx.test.espresso.matcher.ViewMatchers.withId
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.services.storage.TestStorage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Taps every mode in the real app on an emulator, waits for it to finish, checks the
 * measured timings, threads and UI responsiveness, takes a screenshot of the timeline
 * and writes all measurements to task-results-android.txt.
 */
@RunWith(AndroidJUnit4::class)
class TaskRunnerUiTest {

    private fun screenshot(name: String) {
        runCatching {
            val bmp = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
            TestStorage().openOutputFile("screenshots/$name.png").use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }.onFailure { Log.w("TaskRunnerUiTest", "screenshot failed", it) }
    }

    private lateinit var scenario: ActivityScenario<MainActivity>

    private fun runMode(mode: RunMode): UiRun {
        val before = ResultStore.runs.size
        // Tap the button ON the main thread (for SYNC_MAIN this call itself blocks ~3.6 s).
        scenario.onActivity { it.findViewById<android.widget.Button>(MainActivity.buttonId(mode)).performClick() }
        val deadline = System.currentTimeMillis() + 20_000
        while (ResultStore.runs.size == before && System.currentTimeMillis() < deadline) Thread.sleep(100)
        assertTrue("${mode.name} finished in time", ResultStore.runs.size > before)
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
        onView(withId(R.id.summary)).perform(scrollTo())      // show the summary + timeline
        Thread.sleep(600)
        screenshot("%02d_%s".format(mode.ordinal + 1, mode.name.lowercase()))
        return ResultStore.runs.last()
    }

    @Test fun allModes_behaveAsExpected() {
        ActivityScenario.launch(MainActivity::class.java).use { launched ->
            scenario = launched
            Thread.sleep(1_000)
            val sum = TaskEngine.SUM_MS
            val max = TaskEngine.MAX_MS

            val syncMain = runMode(RunMode.SYNC_MAIN)
            assertTrue(syncMain.result.totalMs >= sum)
            assertFalse("blocking the main thread freezes the UI", syncMain.uiResponsive)

            val syncBg = runMode(RunMode.SYNC_BACKGROUND)
            assertTrue(syncBg.result.totalMs >= sum)
            assertTrue("background thread keeps the UI responsive", syncBg.uiResponsive)

            val threads = runMode(RunMode.ASYNC_THREADS)
            assertTrue(threads.result.totalMs in max until (sum * 3 / 4))
            assertTrue(threads.result.records.map { it.thread }.distinct().size > 1)
            assertTrue(threads.uiResponsive)

            val coroutines = runMode(RunMode.ASYNC_COROUTINES)
            assertTrue(coroutines.result.totalMs in max until (sum * 3 / 4))
            assertEquals("all on the main thread", setOf("main"), coroutines.result.records.map { it.thread }.toSet())
            assertTrue("non-blocking: UI responsive although everything ran on main", coroutines.uiResponsive)

            val deps = runMode(RunMode.DEPENDENCIES)
            assertTrue(deps.result.totalMs >= TaskEngine.CRITICAL_PATH_MS)
            assertTrue(deps.result.totalMs < deps.result.sumOfDurationsMs * 3 / 4)

            val timeout = runMode(RunMode.TIMEOUT)
            assertEquals(2, timeout.result.records.count { it.status == TaskStatus.CANCELLED })

            val failure = runMode(RunMode.FAILURE)
            assertEquals(1, failure.result.records.count { it.status == TaskStatus.FAILED })
            assertEquals(3, failure.result.records.count { it.status == TaskStatus.CANCELLED })

            runMode(RunMode.RACE)
            val race = requireNotNull(Regex("\\| synchronized = (\\d+)").find(ResultStore.runs.last().result.note))
            assertEquals((TaskEngine.RACE_WORKERS * TaskEngine.RACE_INCREMENTS).toString(), race.groupValues[1])

            // ---- write every measurement for the report ----
            val text = buildString {
                ResultStore.runs.forEach { run ->
                    val r = run.result
                    appendLine("MODE ${r.mode.name} | total=${r.totalMs}ms | sum=${r.sumOfDurationsMs}ms | " +
                        "speedup=${"%.2f".format(r.speedup)} | heartbeat=${run.heartbeatTicks}/${run.expectedTicks} | " +
                        "uiResponsive=${run.uiResponsive} | ${r.note}")
                    r.records.forEach { t ->
                        appendLine("    ${t.id} ${t.name.padEnd(34)} ${t.startMs.toString().padStart(5)} → ${t.endMs.toString().padStart(5)} ms  " +
                            "${t.status.name.padEnd(9)} thread=${t.thread}")
                    }
                }
            }
            TestStorage().openOutputFile("task-results-android.txt").use { it.write(text.toByteArray()) }
        }
    }
}
