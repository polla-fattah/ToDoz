package com.taskflow.taskflow

import android.content.Context
import android.content.Intent
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService

/** Feeds the widget's scrolling list: a heading for each project, then its tasks. */
class TodayWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext)

    private class Factory(private val context: Context) : RemoteViewsFactory {
        private var data = WidgetData.load(context)

        override fun onCreate() {}
        override fun onDataSetChanged() { data = WidgetData.load(context) }
        override fun onDestroy() {}
        override fun getCount(): Int = data.rows.length()
        override fun getViewTypeCount(): Int = 2
        override fun hasStableIds(): Boolean = false
        override fun getItemId(position: Int): Long = position.toLong()
        override fun getLoadingView(): RemoteViews? = null

        override fun getViewAt(position: Int): RemoteViews {
            val row = data.rows.optJSONObject(position) ?: return RemoteViews(context.packageName, R.layout.widget_item_header)
            return if (row.optString("t") == "h") header(row) else task(row)
        }

        private fun header(row: org.json.JSONObject): RemoteViews {
            val c = data.colors
            val v = RemoteViews(context.packageName, R.layout.widget_item_header)
            v.setTextViewText(R.id.head_name, row.optString("name"))
            v.setTextColor(R.id.head_name, c.text)
            v.setTextViewTextSize(R.id.head_name, TypedValue.COMPLEX_UNIT_SP, 15f * data.scale)
            v.setTextViewText(R.id.head_count, row.optInt("n").toString())
            v.setTextColor(R.id.head_count, c.dim)
            v.setTextViewTextSize(R.id.head_count, TypedValue.COMPLEX_UNIT_SP, 12f * data.scale)
            return v
        }

        private fun task(row: org.json.JSONObject): RemoteViews {
            val c = data.colors
            val s = data.scale
            val id = row.optString("id")
            val v = RemoteViews(context.packageName, R.layout.widget_item_task)
            v.setTextViewText(R.id.item_title, row.optString("title"))
            v.setTextColor(R.id.item_title, c.text)
            v.setTextViewTextSize(R.id.item_title, TypedValue.COMPLEX_UNIT_SP, 15f * s)

            val due = if (row.isNull("due")) "" else row.optString("due")
            val kind = row.optString("kind", "none")
            val dueColour = c.forKind(kind)
            v.setViewVisibility(R.id.item_date, if (due.isEmpty()) View.GONE else View.VISIBLE)
            v.setViewVisibility(R.id.item_date_icon, if (due.isEmpty()) View.GONE else View.VISIBLE)
            v.setTextViewText(R.id.item_date, due)
            v.setTextColor(R.id.item_date, dueColour)
            v.setTextViewTextSize(R.id.item_date, TypedValue.COMPLEX_UNIT_SP, 12f * s)
            v.setInt(R.id.item_date_icon, "setColorFilter", dueColour)

            v.setViewVisibility(R.id.item_repeat, if (row.optBoolean("rec")) View.VISIBLE else View.GONE)
            v.setInt(R.id.item_repeat, "setColorFilter", c.dim)
            val sub = row.optJSONArray("sub")
            v.setViewVisibility(R.id.item_sub, if (sub == null) View.GONE else View.VISIBLE)
            v.setViewVisibility(R.id.item_sub_icon, if (sub == null) View.GONE else View.VISIBLE)
            if (sub != null) {
                v.setTextViewText(R.id.item_sub, "${sub.optInt(0)}/${sub.optInt(1)}")
                v.setTextColor(R.id.item_sub, c.dim)
                v.setTextViewTextSize(R.id.item_sub, TypedValue.COMPLEX_UNIT_SP, 12f * s)
                v.setInt(R.id.item_sub_icon, "setColorFilter", c.dim)
            }
            // With no date, no repeat and no sub-tasks the second line would be empty: hide it.
            val hasMeta = due.isNotEmpty() || row.optBoolean("rec") || sub != null
            v.setViewVisibility(R.id.item_meta, if (hasMeta) View.VISIBLE else View.GONE)

            // The project's name on the right, only when the list is not grouped by project.
            val grouped = data.style.optBoolean("group", true)
            val project = if (row.isNull("project")) "" else row.optString("project")
            v.setViewVisibility(R.id.item_project, if (grouped || project.isEmpty()) View.GONE else View.VISIBLE)
            v.setTextViewText(R.id.item_project, "$project #")
            v.setTextColor(R.id.item_project, c.dim)
            v.setTextViewTextSize(R.id.item_project, TypedValue.COMPLEX_UNIT_SP, 12f * s)

            v.setInt(R.id.item_check, "setColorFilter", priorityColor(row.optInt("p", 4), c))
            v.setInt(R.id.item_line, "setBackgroundColor", c.line)

            v.setOnClickFillInIntent(R.id.item_check, Intent().putExtra("op", "complete").putExtra("id", id))
            v.setOnClickFillInIntent(R.id.item_body, Intent().putExtra("op", "open").putExtra("id", id))
            v.setOnClickFillInIntent(R.id.item_project, Intent().putExtra("op", "open").putExtra("id", id))
            return v
        }

        private fun priorityColor(p: Int, c: WidgetColors): Int = when (p) {
            1 -> 0xFFE5493A.toInt()
            2 -> 0xFFF2994A.toInt()
            3 -> 0xFF4C8DF6.toInt()
            else -> c.dim
        }
    }
}
