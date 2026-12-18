package com.taskflow.taskflow

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Build
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetBackgroundIntent
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * The home-screen widget. The app writes a JSON summary (lib/platform/today_widget.dart): a title, the colours and
 * the rows. This draws the header and background here, and the scrolling list in [TodayWidgetService]:
 *  - a task's circle completes it (a background Dart job runs, the app does not open),
 *  - a task opens it, the + adds a task, the count opens Today,
 *  - the title switches between Today, Next 7 days and Inbox (a background job changes the setting).
 */
class TodayWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val data = WidgetData.load(context)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, build(context, id, data))
        }
        appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.widget_list)
    }

    private fun build(context: Context, widgetId: Int, data: WidgetData): RemoteViews {
        val c = data.colors
        val views = RemoteViews(context.packageName, R.layout.today_widget)

        // Background: a white rounded shape, tinted and made see-through.
        views.setInt(R.id.widget_bg, "setColorFilter", c.bg or 0xFF000000.toInt())
        views.setInt(R.id.widget_bg, "setImageAlpha", data.alpha)

        val title = data.payload.optString("title", context.getString(R.string.widget_today))
        views.setTextViewText(R.id.widget_title, title)
        views.setTextColor(R.id.widget_title, c.accent)
        views.setTextViewTextSize(R.id.widget_title, TypedValue.COMPLEX_UNIT_SP, 20f * data.scale)
        views.setInt(R.id.widget_chevron, "setColorFilter", c.accent)
        val total = data.payload.optInt("total", 0)
        views.setTextViewText(R.id.widget_count, if (total > 0) total.toString() else "")
        views.setTextColor(R.id.widget_count, c.dim)
        views.setInt(R.id.widget_add_disc, "setColorFilter", c.accent)
        views.setInt(R.id.widget_add_plus, "setColorFilter", c.bg or 0xFF000000.toInt())

        views.setTextColor(R.id.widget_empty, c.dim)
        views.setViewVisibility(R.id.widget_empty, if (data.rows.length() == 0) View.VISIBLE else View.GONE)

        // The list, and what a tap on any row does.
        val service = Intent(context, TodayWidgetService::class.java)
        service.putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
        // A distinct address per widget, so Android keeps one adapter for each.
        service.data = Uri.parse(service.toUri(Intent.URI_INTENT_SCHEME))
        @Suppress("DEPRECATION")
        views.setRemoteAdapter(R.id.widget_list, service)
        val template = Intent(context, WidgetActionActivity::class.java)
        // A fill-in intent can only be merged into a mutable PendingIntent.
        views.setPendingIntentTemplate(
            R.id.widget_list,
            PendingIntent.getActivity(context, widgetId, template, PendingIntent.FLAG_UPDATE_CURRENT or mutableFlag()),
        )

        views.setOnClickPendingIntent(R.id.widget_add, open(context, "com.taskflow.taskflow.NEW_TASK"))
        views.setOnClickPendingIntent(R.id.widget_count, open(context, "com.taskflow.taskflow.TODAY"))
        views.setOnClickPendingIntent(R.id.widget_title_box, HomeWidgetBackgroundIntent.getBroadcast(context, Uri.parse("taskflow://source")))
        return views
    }

    private fun mutableFlag(): Int = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0

    private fun open(context: Context, action: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            this.action = action
            // A distinct address per target, so Android keeps one PendingIntent for each.
            data = Uri.parse("taskflow://widget/${action.substringAfterLast('.')}/")
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
}
