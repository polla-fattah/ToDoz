package com.taskflow.geofence;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;
import android.util.Log;

import androidx.annotation.Nullable;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.HashSet;
import java.util.Set;

/**
 * The alarms at a time of day. The app hands over the coming ones as a JSON list of {id, at, taskId, title, body, speak}
 * ([at] in milliseconds since 1970). They are kept in SharedPreferences, so they ring without the app and can be set
 * again after a restart.
 */
final class AlarmScheduler {
    private AlarmScheduler() {}

    static final String PREFS = "taskflow_alarms";
    static final String KEY = "alarms";
    static final String TAG = "ToDozAlarm";

    static final long SNOOZE_MS = 10L * 60 * 1000;

    /** An alarm that came due this recently and has not rung is about to: a new list must not cancel it. */
    static final long ABOUT_TO_RING_MS = 2L * 60 * 1000;

    /** Later than this (the phone was off) an alarm is shown as missed instead of ringing. */
    static final long TOO_LATE_MS = 60L * 60 * 1000;

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    static synchronized JSONArray stored(Context c) {
        try {
            return new JSONArray(prefs(c).getString(KEY, "[]"));
        } catch (JSONException e) {
            return new JSONArray();
        }
    }

    // commit, not apply: the process may be gone a moment after an alarm was handled.
    private static void store(Context c, JSONArray list) {
        prefs(c).edit().putString(KEY, list.toString()).commit();
    }

    static boolean canBeExact(Context c) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true;
        AlarmManager manager = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        return manager != null && manager.canScheduleExactAlarms();
    }

    private static PendingIntent pending(Context c, int id) {
        Intent intent = new Intent(c, AlarmReceiver.class).setAction(AlarmReceiver.FIRE).putExtra("id", id);
        return PendingIntent.getBroadcast(c, id, intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    private static void schedule(Context c, JSONObject alarm) {
        AlarmManager manager = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        if (manager == null) return;
        long at = alarm.optLong("at");
        PendingIntent fire = pending(c, alarm.optInt("id"));
        try {
            if (canBeExact(c)) {
                // As an alarm clock: on time even while the phone is dozing.
                manager.setAlarmClock(new AlarmManager.AlarmClockInfo(at, AlarmNotifications.openTask(c, Alarm.from(alarm))), fire);
                return;
            }
        } catch (SecurityException e) {
            Log.w(TAG, "exact alarms are not allowed: " + e.getMessage());
        }
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, fire);
    }

    private static void cancel(Context c, int id) {
        AlarmManager manager = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        if (manager != null) manager.cancel(pending(c, id));
    }

    /** Sets exactly the alarms in [json], forgetting the others. Returns null, or why the list could not be read. */
    @Nullable
    static synchronized String set(Context c, String json) {
        final JSONArray wanted;
        try {
            wanted = new JSONArray(json);
        } catch (JSONException e) {
            return "The alarms could not be read";
        }
        long now = System.currentTimeMillis();
        Set<Integer> ids = new HashSet<>();
        for (int i = 0; i < wanted.length(); i++) {
            JSONObject a = wanted.optJSONObject(i);
            if (a != null) ids.add(a.optInt("id"));
        }
        JSONArray old = stored(c);
        for (int i = 0; i < old.length(); i++) {
            JSONObject a = old.optJSONObject(i);
            if (a == null || ids.contains(a.optInt("id"))) continue;
            long at = a.optLong("at");
            if (at <= now && now - at < ABOUT_TO_RING_MS) {
                wanted.put(a);
            } else {
                cancel(c, a.optInt("id"));
            }
        }
        store(c, wanted);
        scheduleStored(c);
        return null;
    }

    /** Hands the remembered alarms to Android (again): after a change, a restart or an update of the app. */
    static synchronized void scheduleStored(Context c) {
        JSONArray list = stored(c);
        for (int i = 0; i < list.length(); i++) {
            JSONObject a = list.optJSONObject(i);
            if (a != null) schedule(c, a);
        }
    }

    /** Takes the alarm [id] off the list because its time has come; null if it is not there any more. */
    @Nullable
    static synchronized JSONObject take(Context c, int id) {
        JSONArray list = stored(c);
        JSONArray rest = new JSONArray();
        JSONObject found = null;
        for (int i = 0; i < list.length(); i++) {
            JSONObject a = list.optJSONObject(i);
            if (a == null) continue;
            if (a.optInt("id") == id) found = a;
            else rest.put(a);
        }
        if (found != null) store(c, rest);
        return found;
    }

    /**
     * Rings [alarm] again at [at]. Set here and at once, so a snooze holds even if the app cannot be started; when the
     * app has written the snooze down, its next list replaces this one.
     */
    static synchronized void snooze(Context c, Alarm alarm, long at) {
        int id = ("snooze|" + alarm.taskId).hashCode();
        take(c, id);
        try {
            JSONObject a = new Alarm(alarm.taskId, alarm.title, "Snoozed reminder", alarm.speak).toJson(id, at);
            JSONArray list = stored(c);
            list.put(a);
            store(c, list);
            schedule(c, a);
        } catch (JSONException e) {
            Log.w(TAG, "could not snooze: " + e);
        }
    }
}
