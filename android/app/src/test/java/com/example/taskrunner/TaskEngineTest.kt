package com.example.taskrunner

import com.example.taskrunner.TaskEngine.Companion.CRITICAL_PATH_MS
import com.example.taskrunner.TaskEngine.Companion.MAX_MS
import com.example.taskrunner.TaskEngine.Companion.SUM_MS
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * JVM unit tests: the engine's timing rules with real threads and real time.
 * Margins are generous because CI machines can be slow.
 */
class TaskEngineTest {

    private val engine = TaskEngine()

    private fun RunResult.ofId(id: String) = records.first { it.id == id }

    @Test fun synchronous_takesTheSumOfAllTasks_andRunsInOrder() {
        val r = engine.runSyncOnCurrentThread()
        assertTrue("total ${r.totalMs} >= sum $SUM_MS", r.totalMs >= SUM_MS)
        // each task starts after the previous one ended
        r.records.zipWithNext().forEach { (a, b) -> assertTrue("${b.id} starts after ${a.id} ends", b.startMs >= a.endMs) }
        assertEquals(1, r.records.map { it.thread }.distinct().size)
    }

    @Test fun synchronousOnBackground_isStillSequential() = runBlocking {
        val r = engine.runSyncBackground()
        assertTrue(r.totalMs >= SUM_MS)
        assertTrue("runs on a worker thread, not the test thread",
            r.records.all { it.thread != Thread.currentThread().name })
    }

    @Test fun asyncThreads_runInParallel_onSeveralThreads() = runBlocking {
        val r = engine.runAsyncThreads()
        assertTrue("total ${r.totalMs} >= longest $MAX_MS", r.totalMs >= MAX_MS)
        assertTrue("total ${r.totalMs} well below sum $SUM_MS", r.totalMs < SUM_MS * 0.75)
        assertTrue("more than one thread", r.records.map { it.thread }.distinct().size > 1)
    }

    @Test fun asyncCoroutines_areConcurrent_onOneThread() = runBlocking {
        val r = engine.runAsyncCoroutines()
        assertTrue(r.totalMs >= MAX_MS)
        assertTrue("total ${r.totalMs} well below sum", r.totalMs < SUM_MS * 0.75)
        assertEquals("all tasks shared the caller's single thread", 1, r.records.map { it.thread }.distinct().size)
    }

    @Test fun dependencies_followTheGraph_andTakeTheCriticalPath() = runBlocking {
        val r = engine.runDependencies()
        assertTrue("resize starts after download", r.ofId("T5").startMs >= r.ofId("T1").endMs)
        assertTrue("parse starts after fetch", r.ofId("T6").startMs >= r.ofId("T2").endMs)
        listOf("T3", "T5", "T6").forEach { assertTrue("build after $it", r.ofId("T7").startMs >= r.ofId(it).endMs) }
        assertTrue("total ${r.totalMs} >= critical path", r.totalMs >= CRITICAL_PATH_MS)
        assertTrue("total ${r.totalMs} well below sum ${r.sumOfDurationsMs}", r.totalMs < r.sumOfDurationsMs * 0.75)
    }

    @Test fun timeout_cancelsUnfinishedTasks() = runBlocking {
        val r = engine.runTimeout()
        val done = r.records.filter { it.status == TaskStatus.DONE }.map { it.id }.toSet()
        val cancelled = r.records.filter { it.status == TaskStatus.CANCELLED }.map { it.id }.toSet()
        assertEquals(setOf("T2", "T4"), done)              // 800 ms and 600 ms < 900 ms
        assertEquals(setOf("T1", "T3"), cancelled)         // 1200 ms and 1000 ms > 900 ms
        assertTrue(r.totalMs < 1600)
    }

    @Test fun failure_cancelsSiblings() = runBlocking {
        val r = engine.runFailure()
        assertEquals(TaskStatus.FAILED, r.ofId("T3").status)
        assertEquals(TaskStatus.CANCELLED, r.ofId("T1").status)   // still running at 500 ms
        assertEquals(TaskStatus.CANCELLED, r.ofId("T2").status)
        assertEquals(TaskStatus.CANCELLED, r.ofId("T4").status)
        assertTrue(r.note.contains("failed"))
    }

    @Test fun race_synchronizedCounterIsExact() = runBlocking {
        engine.runRace()
        val race = engine.lastRace!!
        assertEquals(race.expected, race.synchronized)
        assertTrue(race.unsynchronized <= race.expected)
    }
}
