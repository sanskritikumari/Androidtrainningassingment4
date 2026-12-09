package com.example.taskrunner

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Collections

/** One unit of simulated work (like a network call or a database query). */
data class TaskSpec(
    val id: String,
    val name: String,
    val durationMs: Long,
    val failAfterMs: Long? = null          // if set, the task throws after this time
)

enum class TaskStatus { DONE, CANCELLED, FAILED }

/** What actually happened to one task during a run (times are ms since the run started). */
data class TaskRecord(
    val id: String, val name: String,
    val startMs: Long, val endMs: Long,
    val thread: String, val status: TaskStatus
)

enum class RunMode(val title: String, val explanation: String) {
    SYNC_MAIN("1. Synchronous on the MAIN thread",
        "Tasks run one after another and block the main thread: the UI freezes until all finish."),
    SYNC_BACKGROUND("2. Synchronous on a background thread",
        "Still one after another (total = sum), but on a worker thread, so the UI stays responsive."),
    ASYNC_THREADS("3. Asynchronous, parallel threads",
        "Each blocking task gets its own thread (Dispatchers.IO): total ≈ the longest task."),
    ASYNC_COROUTINES("4. Asynchronous, coroutines (non-blocking)",
        "async + delay: tasks suspend instead of blocking, so all run concurrently on ONE thread (main)."),
    DEPENDENCIES("5. Async with dependencies",
        "Resize waits for Download, Parse waits for Fetch, Build waits for all: total ≈ critical path."),
    TIMEOUT("6. Async with a 0.9 s timeout",
        "withTimeoutOrNull(900): tasks shorter than 0.9 s finish, the rest are CANCELLED."),
    FAILURE("7. Async with a failing task",
        "Task 3 fails at 0.5 s: structured concurrency cancels its siblings and reports the error."),
    RACE("8. Shared counter: race vs synchronized",
        "4 threads increment one counter at the same time: without synchronization updates are lost; with a lock it is exact.")
}

data class RunResult(
    val mode: RunMode,
    val totalMs: Long,
    val sumOfDurationsMs: Long,
    val records: List<TaskRecord>,
    val note: String = ""
) {
    val speedup: Double get() = if (totalMs == 0L) 0.0 else sumOfDurationsMs.toDouble() / totalMs
}

/**
 * Runs the same tasks synchronously and asynchronously and measures what happens.
 * Pure Kotlin (no Android imports), so it is unit-tested on the JVM too.
 */
class TaskEngine(
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val cpu: CoroutineDispatcher = Dispatchers.Default
) {
    companion object {
        val TASKS = listOf(
            TaskSpec("T1", "Download image", 1200),
            TaskSpec("T2", "Fetch profile JSON", 800),
            TaskSpec("T3", "Query database", 1000),
            TaskSpec("T4", "Compress logs", 600)
        )
        val SUM_MS = TASKS.sumOf { it.durationMs }        // 3600
        val MAX_MS = TASKS.maxOf { it.durationMs }        // 1200

        // Dependency graph: T1 → T5, T2 → T6, then T7 needs T3, T5, T6
        val RESIZE = TaskSpec("T5", "Resize image (needs T1)", 500)
        val PARSE = TaskSpec("T6", "Parse JSON (needs T2)", 300)
        val BUILD = TaskSpec("T7", "Build screen (needs T3,T5,T6)", 200)
        const val CRITICAL_PATH_MS = 1200L + 500L + 200L   // T1 → T5 → T7

        const val TIMEOUT_MS = 900L
        const val RACE_WORKERS = 4
        const val RACE_INCREMENTS = 200_000
    }

    private fun now() = System.nanoTime() / 1_000_000

    private class Recorder(val t0: Long) {
        val records: MutableList<TaskRecord> = Collections.synchronizedList(mutableListOf())
        fun add(spec: TaskSpec, start: Long, end: Long, thread: String, status: TaskStatus) {
            records += TaskRecord(spec.id, spec.name, start - t0, end - t0, thread, status)
        }
        fun sorted() = synchronized(records) { records.sortedBy { it.startMs } }
    }

    /**
     * Real thread name. In debug mode (e.g. JVM tests run with -ea) kotlinx.coroutines appends
     * " @coroutine#N" to the name, which would make one thread look like several.
     */
    private fun threadName() = Thread.currentThread().name.substringBefore(" @coroutine")

    /** BLOCKING work: occupies the current thread for the whole duration. */
    private fun blockingWork(spec: TaskSpec, rec: Recorder) {
        val start = now()
        Thread.sleep(spec.durationMs)
        rec.add(spec, start, now(), threadName(), TaskStatus.DONE)
    }

    /** NON-BLOCKING work: suspends, freeing the thread for other coroutines meanwhile. */
    private suspend fun suspendingWork(spec: TaskSpec, rec: Recorder) {
        val start = now()
        val thread = threadName()
        try {
            if (spec.failAfterMs != null) {
                delay(spec.failAfterMs)
                rec.add(spec, start, now(), thread, TaskStatus.FAILED)
                throw IllegalStateException("${spec.name} failed")
            }
            delay(spec.durationMs)
            rec.add(spec, start, now(), thread, TaskStatus.DONE)
        } catch (e: CancellationException) {
            rec.add(spec, start, now(), thread, TaskStatus.CANCELLED)
            throw e                               // always re-throw cancellation
        }
    }

    // ---------------------------------------------------------------- 1. SYNCHRONOUS

    /** Mode 1: blocks the CALLING thread. Called from a click handler, it freezes the UI. */
    fun runSyncOnCurrentThread(): RunResult {
        val rec = Recorder(now())
        TASKS.forEach { blockingWork(it, rec) }
        return RunResult(RunMode.SYNC_MAIN, now() - rec.t0, SUM_MS, rec.sorted())
    }

    /** Mode 2: same sequential code, moved to one background thread. */
    suspend fun runSyncBackground(): RunResult = withContext(io) {
        val rec = Recorder(now())
        TASKS.forEach { blockingWork(it, rec) }
        RunResult(RunMode.SYNC_BACKGROUND, now() - rec.t0, SUM_MS, rec.sorted())
    }

    // ---------------------------------------------------------------- 2. ASYNCHRONOUS

    /** Mode 3: blocking tasks in parallel, one thread each. */
    suspend fun runAsyncThreads(): RunResult = coroutineScope {
        val rec = Recorder(now())
        TASKS.map { spec -> async(io) { blockingWork(spec, rec) } }.awaitAll()
        RunResult(RunMode.ASYNC_THREADS, now() - rec.t0, SUM_MS, rec.sorted(),
            "threads used: ${rec.sorted().map { it.thread }.distinct().size}")
    }

    /** Mode 4: non-blocking tasks, concurrently, on the caller's thread (main in the app). */
    suspend fun runAsyncCoroutines(): RunResult = coroutineScope {
        val rec = Recorder(now())
        TASKS.map { spec -> async { suspendingWork(spec, rec) } }.awaitAll()
        RunResult(RunMode.ASYNC_COROUTINES, now() - rec.t0, SUM_MS, rec.sorted(),
            "threads used: ${rec.sorted().map { it.thread }.distinct().size}")
    }

    /** Mode 5: a task graph. Each task waits only for what it needs. */
    suspend fun runDependencies(): RunResult = coroutineScope {
        val rec = Recorder(now())
        val download = async { suspendingWork(TASKS[0], rec) }
        val profile = async { suspendingWork(TASKS[1], rec) }
        val database = async { suspendingWork(TASKS[2], rec) }
        val compress = async { suspendingWork(TASKS[3], rec) }
        val resize = async { download.await(); suspendingWork(RESIZE, rec) }
        val parse = async { profile.await(); suspendingWork(PARSE, rec) }
        awaitAll(database, resize, parse, compress)
        suspendingWork(BUILD, rec)
        val sum = SUM_MS + RESIZE.durationMs + PARSE.durationMs + BUILD.durationMs
        RunResult(RunMode.DEPENDENCIES, now() - rec.t0, sum, rec.sorted(),
            "critical path T1→T5→T7 = ${CRITICAL_PATH_MS} ms")
    }

    /** Mode 6: give up on whatever is not finished after TIMEOUT_MS. */
    suspend fun runTimeout(): RunResult {
        val rec = Recorder(now())
        val finished = withTimeoutOrNull(TIMEOUT_MS) {
            coroutineScope { TASKS.map { spec -> async { suspendingWork(spec, rec) } }.awaitAll() }
        }
        val done = rec.sorted().count { it.status == TaskStatus.DONE }
        return RunResult(RunMode.TIMEOUT, now() - rec.t0, SUM_MS, rec.sorted(),
            if (finished == null) "timed out after $TIMEOUT_MS ms: $done of ${TASKS.size} tasks finished" else "all finished")
    }

    /** Mode 7: one child fails, so coroutineScope cancels the others and rethrows. */
    suspend fun runFailure(): RunResult {
        val rec = Recorder(now())
        val tasks = TASKS.map { if (it.id == "T3") it.copy(failAfterMs = 500) else it }
        val error = try {
            coroutineScope { tasks.map { spec -> async { suspendingWork(spec, rec) } }.awaitAll() }
            null
        } catch (e: IllegalStateException) {
            e.message
        }
        return RunResult(RunMode.FAILURE, now() - rec.t0, SUM_MS, rec.sorted(),
            "caught: $error; siblings cancelled: ${rec.sorted().count { it.status == TaskStatus.CANCELLED }}")
    }

    /**
     * Mode 8: the same increment loop without and with synchronization.
     * A start gate releases all workers at the same moment, so their loops really overlap.
     */
    suspend fun runRace(): RunResult {
        val rec = Recorder(now())
        val expected = RACE_WORKERS * RACE_INCREMENTS

        var unsafeCounter = 0                     // shared, unprotected
        val gate1 = CompletableDeferred<Unit>()
        withContext(cpu) {
            repeat(RACE_WORKERS) { i ->
                launch {
                    gate1.await()
                    val start = now()
                    repeat(RACE_INCREMENTS) { unsafeCounter++ }     // read-modify-write: NOT atomic
                    rec.add(TaskSpec("U${i + 1}", "Unsynchronized worker ${i + 1}", 0), start, now(), threadName(), TaskStatus.DONE)
                }
            }
            gate1.complete(Unit)
        }

        var safeCounter = 0
        val lock = Any()
        val gate2 = CompletableDeferred<Unit>()
        withContext(cpu) {
            repeat(RACE_WORKERS) { i ->
                launch {
                    gate2.await()
                    val start = now()
                    repeat(RACE_INCREMENTS) { synchronized(lock) { safeCounter++ } }   // one thread at a time
                    rec.add(TaskSpec("S${i + 1}", "Synchronized worker ${i + 1} (lock)", 0), start, now(), threadName(), TaskStatus.DONE)
                }
            }
            gate2.complete(Unit)
        }
        return RunResult(RunMode.RACE, now() - rec.t0, 0, rec.sorted(),
            "expected $expected | unsynchronized = $unsafeCounter (lost ${expected - unsafeCounter}) | synchronized = $safeCounter")
            .also { lastRace = RaceOutcome(expected, unsafeCounter, safeCounter) }
    }

    data class RaceOutcome(val expected: Int, val unsynchronized: Int, val synchronized: Int)
    @Volatile var lastRace: RaceOutcome? = null
        private set
}
