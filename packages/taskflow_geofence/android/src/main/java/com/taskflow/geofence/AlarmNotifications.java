package com.taskflow.geofence;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.RingtoneManager;
import android.net.Uri;
import android.os.Build;

import androidx.core.app.NotificationCompat;

/** The notifications of a ringing alarm, and of one that nobody answered. */
final class AlarmNotifications {
    private AlarmNotifications() {}

    /** Shown while {@link AlarmService} makes the sound itself, so this channel is silent. */
    static final String RINGING = "alarm_reminders";

    /** For when the service may not run: Android itself plays the alarm sound of this channel, over and over. */
    static final String RINGING_BY_SYSTEM = "alarm_reminders_sound";

    static final String MISSED = "alarm_missed";

    static NotificationManager manager(Context c) {
        return (NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE);
    }

    static void createChannels(Context c) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        NotificationManager manager = manager(c);
        if (manager == null) return;

        NotificationChannel ringing = new NotificationChannel(RINGING, "Alarm reminders", NotificationManager.IMPORTANCE_HIGH);
        ringing.setDescription("Reminders that ring until you answer them");
        ringing.setSound(null, null);
        ringing.enableVibration(false); // the service vibrates
        ringing.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
        manager.createNotificationChannel(ringing);

        NotificationChannel bySystem = new NotificationChannel(RINGING_BY_SYSTEM, "Alarm reminders (backup)", NotificationManager.IMPORTANCE_HIGH);
        bySystem.setDescription("Used when the phone does not let ToDoz ring by itself, for example without the exact alarm permission");
        bySystem.setSound(alarmSound(), alarmAudio());
        bySystem.enableVibration(true);
        bySystem.setVibrationPattern(AlarmSound.VIBRATION);
        bySystem.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
        manager.createNotificationChannel(bySystem);

        NotificationChannel missed = new NotificationChannel(MISSED, "Missed alarm reminders", NotificationManager.IMPORTANCE_DEFAULT);
        missed.setDescription("Alarm reminders that rang without an answer");
        manager.createNotificationChannel(missed);
    }

    /** The alarm stream: heard on vibrate, and through Do Not Disturb when that lets alarms through (it does by default). */
    static AudioAttributes alarmAudio() {
        return new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build();
    }

    /** The phone's alarm sound, or its ringtone if there is none. */
    static Uri alarmSound() {
        Uri sound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM);
        return sound != null ? sound : RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE);
    }

    private static PendingIntent answer(Context c, Alarm alarm, String action) {
        Intent intent = alarm.writeTo(new Intent(c, AlarmReceiver.class).setAction(action));
        return PendingIntent.getBroadcast(c, (action + alarm.taskId).hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    static PendingIntent screen(Context c, Alarm alarm) {
        Intent intent = alarm.writeTo(new Intent(c, AlarmActivity.class)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_USER_ACTION);
        return PendingIntent.getActivity(c, ("screen" + alarm.taskId).hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    /** Opens the task in the app: its MainActivity answers OPEN_TASK with the task id. */
    static PendingIntent openTask(Context c, Alarm alarm) {
        Intent open = c.getPackageManager().getLaunchIntentForPackage(c.getPackageName());
        if (open == null) open = new Intent().setPackage(c.getPackageName());
        if (!alarm.isTest()) open.setAction("com.taskflow.taskflow.OPEN_TASK").putExtra("id", alarm.taskId);
        open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(c, ("open" + alarm.taskId).hashCode(), open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    static Notification ringing(Context c, Alarm alarm, boolean bySystem) {
        NotificationCompat.Builder builder = new NotificationCompat.Builder(c, bySystem ? RINGING_BY_SYSTEM : RINGING)
                .setSmallIcon(c.getApplicationInfo().icon)
                .setContentTitle(alarm.title)
                .setContentText(alarm.body)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setAutoCancel(false)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .setContentIntent(screen(c, alarm))
                .setFullScreenIntent(screen(c, alarm), true)
                .setDeleteIntent(answer(c, alarm, AlarmReceiver.DISMISS)) // Android 14 lets people swipe it away
                .addAction(0, "Done", answer(c, alarm, AlarmReceiver.DONE))
                .addAction(0, "Snooze 10 min", answer(c, alarm, AlarmReceiver.SNOOZE))
                .addAction(0, "Dismiss", answer(c, alarm, AlarmReceiver.DISMISS));
        if (bySystem && Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            builder.setSound(alarmSound(), android.media.AudioManager.STREAM_ALARM).setVibrate(AlarmSound.VIBRATION);
        }
        Notification n = builder.build();
        if (bySystem) n.flags |= Notification.FLAG_INSISTENT; // the sound repeats until it is answered
        return n;
    }

    static void showMissed(Context c, Alarm alarm) {
        createChannels(c);
        NotificationManager manager = manager(c);
        if (manager == null) return;
        NotificationCompat.Builder builder = new NotificationCompat.Builder(c, MISSED)
                .setSmallIcon(c.getApplicationInfo().icon)
                .setContentTitle(alarm.title)
                .setContentText("Missed alarm: " + alarm.body)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setAutoCancel(true)
                .setContentIntent(openTask(c, alarm))
                .addAction(0, "Done", answer(c, alarm, AlarmReceiver.DONE))
                .addAction(0, "Snooze 10 min", answer(c, alarm, AlarmReceiver.SNOOZE));
        try {
            manager.notify(alarm.notificationId(), builder.build());
        } catch (SecurityException ignored) {
            // Notifications are not allowed; nothing to do.
        }
    }
}
