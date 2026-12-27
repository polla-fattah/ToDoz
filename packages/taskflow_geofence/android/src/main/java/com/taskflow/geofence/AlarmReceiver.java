package com.taskflow.geofence;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.util.Log;

import org.json.JSONObject;

/** An alarm's time has come, one of its buttons was pressed, or Android forgot the alarms and wants them again. */
public class AlarmReceiver extends BroadcastReceiver {
    static final String FIRE = "com.taskflow.geofence.ALARM_FIRE";
    static final String DONE = "com.taskflow.geofence.ALARM_DONE";
    static final String SNOOZE = "com.taskflow.geofence.ALARM_SNOOZE";
    static final String DISMISS = "com.taskflow.geofence.ALARM_DISMISS";
    static final String TIMEOUT = "com.taskflow.geofence.ALARM_TIMEOUT";

    @Override
    public void onReceive(Context context, Intent intent) {
        String action = intent == null ? null : intent.getAction();
        if (action == null) return;
        if (FIRE.equals(action)) {
            fire(context, intent.getIntExtra("id", 0));
            return;
        }
        Alarm alarm = Alarm.from(intent);
        if (alarm != null) {
            answer(context, action, alarm);
        } else {
            // A restart, an update of the app, or exact alarms were just allowed.
            AlarmScheduler.scheduleStored(context);
        }
    }

    private static void fire(Context context, int id) {
        JSONObject due = AlarmScheduler.take(context, id);
        if (due == null) return; // removed in the meantime
        Alarm alarm = Alarm.from(due);
        if (System.currentTimeMillis() - due.optLong("at") > AlarmScheduler.TOO_LATE_MS) {
            AlarmNotifications.showMissed(context, alarm);
        } else {
            AlarmService.ring(context, alarm);
        }
    }

    /** Carries out a button of the notification or of the alarm screen. */
    static void answer(Context context, String action, Alarm alarm) {
        AlarmService.stop(context, alarm, TIMEOUT.equals(action));
        if (DONE.equals(action)) {
            if (!alarm.isTest()) tellApp(context, "taskflow://complete?id=" + Uri.encode(alarm.taskId));
        } else if (SNOOZE.equals(action)) {
            long until = System.currentTimeMillis() + AlarmScheduler.SNOOZE_MS;
            AlarmScheduler.snooze(context, alarm, until);
            if (!alarm.isTest()) tellApp(context, "taskflow://snooze?id=" + Uri.encode(alarm.taskId) + "&until=" + until);
        }
    }

    /** Runs the app's own code for it in the background, the way a tap on the home-screen widget does. */
    private static void tellApp(Context context, String uri) {
        try {
            context.sendBroadcast(new Intent("es.antonborri.home_widget.action.BACKGROUND", Uri.parse(uri))
                    .setClassName(context.getPackageName(), "es.antonborri.home_widget.HomeWidgetBackgroundReceiver"));
        } catch (RuntimeException e) {
            Log.w(AlarmScheduler.TAG, "could not reach the app: " + e);
        }
    }
}
