package com.example.taskrunner

import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch
import java.util.concurrent.CopyOnWriteArrayList

/** What a finished run looked like from the UI's point of view (read by the instrumented test). */
data class UiRun(val result: RunResult, val heartbeatTicks: Int, val expectedTicks: Int) {
    /** Responsive if the main thread managed at least a third of its expected heartbeat ticks. */
    val uiResponsive: Boolean get() = expectedTicks == 0 || heartbeatTicks * 3 >= expectedTicks
}

object ResultStore {
    val runs = CopyOnWriteArrayList<UiRun>()
}

/**
 * One screen: a HEARTBEAT that ticks every 100 ms on the main thread (it stops when the main
 * thread is blocked), a button per mode, a Gantt chart of the last run and its numbers.
 */
class MainActivity : AppCompatActivity() {

    private val engine = TaskEngine()
    private val main = Handler(Looper.getMainLooper())
    private var heartbeat = 0
    private lateinit var heartbeatView: TextView
    private lateinit var summary: TextView
    private lateinit var explanation: TextView
    private lateinit var gantt: GanttView
    private val buttons = mutableListOf<Button>()

    private val tick = object : Runnable {
        override fun run() {
            heartbeat++
            heartbeatView.text = "UI heartbeat: $heartbeat ${"●○".let { if (heartbeat % 2 == 0) it[0] else it[1] }}"
            main.postDelayed(this, 100)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        title = "Sync vs Async Task Runner"

        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(24, 16, 24, 32) }
        heartbeatView = TextView(this).apply {
            id = R.id.heartbeat; textSize = 18f; setTextColor(Color.rgb(25, 118, 210))
        }
        column.addView(heartbeatView)
        column.addView(TextView(this).apply {
            text = "The heartbeat is updated by the main thread every 100 ms. If it stops, the UI is frozen."
            textSize = 12f
        })

        RunMode.entries.forEach { mode ->
            val b = Button(this).apply {
                id = buttonId(mode)
                text = mode.title
                isAllCaps = false
                setOnClickListener { run(mode) }
            }
            buttons += b
            column.addView(b)
        }

        explanation = TextView(this).apply { textSize = 13f; setPadding(0, 16, 0, 8) }
        summary = TextView(this).apply { id = R.id.summary; textSize = 14f; setTextColor(Color.BLACK); setPadding(0, 0, 0, 12) }
        gantt = GanttView(this)
        column.addView(explanation)
        column.addView(summary)
        column.addView(gantt, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        setContentView(ScrollView(this).apply { id = R.id.scroll; addView(column) })
    }

    override fun onStart() { super.onStart(); main.post(tick) }
    override fun onStop() { super.onStop(); main.removeCallbacks(tick) }

    private fun run(mode: RunMode) {
        buttons.forEach { it.isEnabled = false }
        explanation.text = mode.explanation
        summary.text = "Running ${mode.title}…"
        val beatsBefore = heartbeat

        if (mode == RunMode.SYNC_MAIN) {
            // Deliberately WRONG: blocking work directly on the main thread. The UI freezes.
            val result = engine.runSyncOnCurrentThread()
            finish(result, beatsBefore)
            return
        }
        lifecycleScope.launch {                                   // runs on the main thread
            val result = when (mode) {
                RunMode.SYNC_BACKGROUND -> engine.runSyncBackground()
                RunMode.ASYNC_THREADS -> engine.runAsyncThreads()
                RunMode.ASYNC_COROUTINES -> engine.runAsyncCoroutines()
                RunMode.DEPENDENCIES -> engine.runDependencies()
                RunMode.TIMEOUT -> engine.runTimeout()
                RunMode.FAILURE -> engine.runFailure()
                RunMode.RACE -> engine.runRace()
                RunMode.SYNC_MAIN -> error("handled above")
            }
            finish(result, beatsBefore)
        }
    }

    private fun finish(result: RunResult, beatsBefore: Int) {
        val ticks = heartbeat - beatsBefore
        val expected = (result.totalMs / 100).toInt()
        val run = UiRun(result, ticks, expected)
        summary.text = buildString {
            appendLine("Done: ${result.mode.name}")
            append("Total: ${result.totalMs} ms")
            if (result.sumOfDurationsMs > 0) {
                append("   (sum of task times ${result.sumOfDurationsMs} ms, speed-up ×${"%.1f".format(result.speedup)})")
            }
            appendLine()
            appendLine("UI heartbeat during run: $ticks / ~$expected ticks → " +
                if (run.uiResponsive) "UI stayed RESPONSIVE" else "UI was FROZEN")
            if (result.note.isNotEmpty()) appendLine(result.note)
        }
        gantt.show(result)
        buttons.forEach { it.isEnabled = true }
        ResultStore.runs += run
    }

    companion object {
        fun buttonId(mode: RunMode) = 1000 + mode.ordinal
    }
}
