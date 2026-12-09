package com.example.taskrunner

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.view.View

/** Draws each task as a horizontal bar on a shared time axis, so you SEE sequential vs parallel. */
class GanttView(context: Context) : View(context) {

    private var records: List<TaskRecord> = emptyList()
    private var totalMs: Long = 1
    private val bar = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 30f; color = Color.DKGRAY }
    private val small = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 24f; color = Color.GRAY }
    private val rect = RectF()
    private val rowHeight = 78f
    private val labelWidth = 330f

    fun show(result: RunResult) {
        records = result.records
        totalMs = maxOf(result.totalMs, result.records.maxOfOrNull { it.endMs } ?: 1, 1)
        requestLayout()
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = (maxOf(records.size, 1) * rowHeight + 50).toInt()
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), h)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (records.isEmpty()) {
            canvas.drawText("Run a mode to see its timeline", 20f, 40f, text)
            return
        }
        val chartWidth = width - labelWidth - 20f
        records.forEachIndexed { i, r ->
            val top = i * rowHeight + 10f
            canvas.drawText(r.id + " " + r.name.take(16), 10f, top + 32f, text)
            canvas.drawText(r.thread.take(22), 10f, top + 60f, small)
            val left = labelWidth + chartWidth * r.startMs / totalMs
            val right = labelWidth + chartWidth * maxOf(r.endMs, r.startMs + 1) / totalMs
            bar.color = when (r.status) {
                TaskStatus.DONE -> Color.rgb(67, 160, 71)
                TaskStatus.CANCELLED -> Color.rgb(158, 158, 158)
                TaskStatus.FAILED -> Color.rgb(229, 57, 53)
            }
            rect.set(left, top + 8f, maxOf(right, left + 6f), top + rowHeight - 18f)
            canvas.drawRoundRect(rect, 10f, 10f, bar)
        }
        canvas.drawText("0", labelWidth, height - 8f, small)
        canvas.drawText("$totalMs ms", width - 140f, height - 8f, small)
    }
}
