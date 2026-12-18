package com.taskflow.taskflow

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import es.antonborri.home_widget.HomeWidgetBackgroundReceiver

/**
 * Receives the taps on the widget's list (a list can only have one PendingIntent, so every row tap lands here)
 * and passes them on without showing anything:
 *  - "complete": takes the task off the widget at once and starts the background Dart job that completes it,
 *  - "open": opens the task in the app.
 */
class WidgetActionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val id = intent.getStringExtra("id") ?: ""
        when (intent.getStringExtra("op")) {
            "complete" -> if (id.isNotEmpty()) {
                WidgetData.removeTask(this, id)
                WidgetData.redraw(this)
                val job = Intent(this, HomeWidgetBackgroundReceiver::class.java).apply {
                    action = "es.antonborri.home_widget.action.BACKGROUND"
                    data = Uri.parse("taskflow://complete?id=" + Uri.encode(id))
                }
                sendBroadcast(job)
            }
            "open" -> if (id.isNotEmpty()) {
                startActivity(Intent(this, MainActivity::class.java).apply {
                    action = "com.taskflow.taskflow.OPEN_TASK"
                    data = Uri.parse("taskflow://widget/OPEN_TASK/$id")
                    putExtra("id", id)
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                })
            }
        }
        finish()
        overridePendingTransition(0, 0)
    }
}
