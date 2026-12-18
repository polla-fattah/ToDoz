package com.taskflow.taskflow

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.res.Configuration
import org.json.JSONArray
import org.json.JSONObject

/** The colours the widget is drawn with, as the app chose them (see lib/platform/widget_style.dart). */
class WidgetColors(json: JSONObject) {
    val bg = json.optLong("bg").toInt()
    val text = json.optLong("text").toInt()
    val dim = json.optLong("dim").toInt()
    val line = json.optLong("line").toInt()
    val accent = json.optLong("accent").toInt()
    val late = json.optLong("late").toInt()
    val today = json.optLong("today").toInt()
    val soon = json.optLong("soon").toInt()

    fun forKind(kind: String): Int = when (kind) {
        "late" -> late
        "today" -> today
        "soon" -> soon
        else -> dim
    }
}

/**
 * What the app last wrote for the widget (the JSON under `today_json`, see lib/platform/today_widget.dart) and how
 * it is looked at: the colours (light or dark when the widget follows the phone), the opacity and the text size.
 */
class WidgetData(val payload: JSONObject, context: Context) {
    val style: JSONObject = payload.optJSONObject("style") ?: JSONObject()
    val rows: JSONArray = payload.optJSONArray("rows") ?: JSONArray()
    val colors: WidgetColors
    /** 0 to 255. */
    val alpha: Int = (style.optInt("opacity", 90).coerceIn(20, 100) * 255 / 100)
    /** Multiplies the base text sizes: small, normal, large. */
    val scale: Float = when (style.optInt("textSize", 1)) { 0 -> 0.88f; 2 -> 1.15f; else -> 1f }

    init {
        val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val pick = if (style.optBoolean("auto", false) && night) "colorsDark" else "colors"
        colors = WidgetColors(style.optJSONObject(pick) ?: JSONObject())
    }

    companion object {
        const val PREFS = "HomeWidgetPreferences" // the file the home_widget plugin writes
        const val KEY = "today_json"

        fun load(context: Context): WidgetData {
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
            val json = try { JSONObject(raw ?: "{}") } catch (e: Exception) { JSONObject() }
            return WidgetData(json, context)
        }

        /**
         * Takes a task out of the stored list at once, when its circle is tapped, so the widget does not wait for
         * the background job to finish. The job then writes the real list.
         */
        fun removeTask(context: Context, id: String) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val json = try { JSONObject(prefs.getString(KEY, null) ?: return) } catch (e: Exception) { return }
            val rows = json.optJSONArray("rows") ?: return
            val kept = JSONArray()
            for (i in 0 until rows.length()) {
                val r = rows.getJSONObject(i)
                if (r.optString("t") == "task" && r.optString("id") == id) continue
                kept.put(r)
            }
            // A heading with no tasks under it goes too, and the others show their new count.
            val clean = JSONArray()
            var i = 0
            while (i < kept.length()) {
                val r = kept.getJSONObject(i)
                if (r.optString("t") == "h") {
                    var n = 0
                    var j = i + 1
                    while (j < kept.length() && kept.getJSONObject(j).optString("t") == "task") { n++; j++ }
                    if (n == 0) { i++; continue }
                    r.put("n", n)
                }
                clean.put(r)
                i++
            }
            json.put("rows", clean)
            json.put("total", maxOf(0, json.optInt("total", 1) - 1))
            prefs.edit().putString(KEY, json.toString()).apply()
        }

        fun redraw(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, TodayWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val intent = android.content.Intent(context, TodayWidgetProvider::class.java).apply {
                action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
            }
            context.sendBroadcast(intent)
            manager.notifyAppWidgetViewDataChanged(ids, R.id.widget_list)
        }
    }
}
