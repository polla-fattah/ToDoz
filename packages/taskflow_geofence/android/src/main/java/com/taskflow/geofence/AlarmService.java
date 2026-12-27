package com.taskflow.geofence;

import android.app.AlarmManager;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.app.ServiceCompat;
import androidx.core.content.ContextCompat;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Rings: a time that came ({@link AlarmReceiver}) and a place that was reached ({@link GeofenceReceiver}) both end in
 * {@link #ring}. The service makes the sound and keeps it going while the phone sleeps; its notification opens
 * {@link AlarmActivity} over the lock screen. Where the service may not run, Android plays the sound of the
 * notification instead, so the alarm is heard either way.
 *
 * Several tasks can ring at once (two reminders at one place): each has its notification, and the sound goes on until
 * the last one is answered.
 */
public class AlarmService extends Service {
    /** Without an answer the ringing ends and leaves a "missed" notification. */
    static final long RING_FOR_MS = 5L * 60 * 1000;

    interface Watcher {
        void changed();
    }

    /** What is ringing now, by task id, oldest first. Only touched on the main thread. */
    static final Map<String, Alarm> ringing = new LinkedHashMap<>();

    private static final List<Watcher> watchers = new ArrayList<>();
    private static final Handler handler = new Handler(Looper.getMainLooper());
    @Nullable private static AlarmService running;
    @Nullable private static PowerManager.WakeLock awake;

    private AlarmSound sound;

    static void watch(Watcher w) {
        watchers.add(w);
    }

    static void unwatch(Watcher w) {
        watchers.remove(w);
    }

    private static void tellWatchers() {
        for (Watcher w : new ArrayList<>(watchers)) w.changed();
    }

    // --- starting and answering ----------------------------------------------------------------------------------

    static void ring(Context context, Alarm alarm) {
        Context c = context.getApplicationContext();
        AlarmNotifications.createChannels(c);
        stayAwake(c);
        // Android lets an alarm app run this kind of service only while it may set exact alarms.
        if (AlarmScheduler.canBeExact(c)) {
            try {
                ContextCompat.startForegroundService(c, alarm.writeTo(new Intent(c, AlarmService.class)));
                return;
            } catch (RuntimeException e) {
                Log.w(AlarmScheduler.TAG, "the alarm service may not start: " + e);
            }
        }
        ringBySystem(c, alarm);
    }

    private static void ringBySystem(Context c, Alarm alarm) {
        ringing.put(alarm.taskId, alarm);
        NotificationManager manager = AlarmNotifications.manager(c);
        try {
            if (manager != null) manager.notify(alarm.notificationId(), AlarmNotifications.ringing(c, alarm, true));
        } catch (SecurityException e) {
            Log.w(AlarmScheduler.TAG, "notifications are not allowed");
        }
        AlarmManager alarms = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        // This process may be gone by then, so Android calls back to end the ringing.
        if (alarms != null) alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, System.currentTimeMillis() + RING_FOR_MS, timeout(c, alarm));
        letSleep();
        tellWatchers();
    }

    private static PendingIntent timeout(Context c, Alarm alarm) {
        Intent intent = alarm.writeTo(new Intent(c, AlarmReceiver.class).setAction(AlarmReceiver.TIMEOUT));
        return PendingIntent.getBroadcast(c, ("timeout" + alarm.taskId).hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    /** Ends the ringing of [alarm]: it was answered, or [missed]. */
    static void stop(Context context, Alarm alarm, boolean missed) {
        Context c = context.getApplicationContext();
        ringing.remove(alarm.taskId);
        handler.removeCallbacksAndMessages(alarm.taskId);
        AlarmManager alarms = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        if (alarms != null) alarms.cancel(timeout(c, alarm));
        AlarmService service = running;
        if (service != null) service.update();
        NotificationManager manager = AlarmNotifications.manager(c);
        if (manager != null) manager.cancel(alarm.notificationId());
        if (missed && !alarm.isTest()) AlarmNotifications.showMissed(c, alarm);
        tellWatchers();
    }

    private static void stayAwake(Context c) {
        PowerManager power = (PowerManager) c.getSystemService(Context.POWER_SERVICE);
        if (power == null) return;
        if (awake == null) {
            awake = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "todoz:alarm");
            awake.setReferenceCounted(false);
        }
        awake.acquire(RING_FOR_MS + 30_000);
    }

    private static void letSleep() {
        if (awake != null && awake.isHeld()) awake.release();
    }

    // --- the service ---------------------------------------------------------------------------------------------

    @Override
    public void onCreate() {
        super.onCreate();
        running = this;
        sound = new AlarmSound(this);
    }

    @Override
    public int onStartCommand(@Nullable Intent intent, int flags, int startId) {
        final Alarm alarm = Alarm.from(intent);
        if (alarm == null) {
            if (ringing.isEmpty()) stopSelf();
            return START_NOT_STICKY;
        }
        ringing.put(alarm.taskId, alarm);
        try {
            show(alarm);
        } catch (RuntimeException e) {
            Log.w(AlarmScheduler.TAG, "the alarm service may not run: " + e);
            stopSelf();
            ringBySystem(this, alarm);
            return START_NOT_STICKY;
        }
        sound.start();
        if (alarm.speak) sound.speak("Reminder: " + alarm.title);
        handler.removeCallbacksAndMessages(alarm.taskId);
        handler.postAtTime(() -> stop(this, alarm, true), alarm.taskId, android.os.SystemClock.uptimeMillis() + RING_FOR_MS);
        tellWatchers();
        return START_REDELIVER_INTENT;
    }

    private void show(@NonNull Alarm alarm) {
        ServiceCompat.startForeground(this, alarm.notificationId(), AlarmNotifications.ringing(this, alarm, false),
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ? ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED : 0);
        // A service holds one notification; the others that ring are ordinary ones.
        NotificationManager manager = AlarmNotifications.manager(this);
        for (Alarm other : ringing.values()) {
            if (manager != null && other != alarm) manager.notify(other.notificationId(), AlarmNotifications.ringing(this, other, false));
        }
    }

    /** One alarm was answered: go on for those that are left, or finish. */
    private void update() {
        if (ringing.isEmpty()) {
            sound.stop();
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE);
            stopSelf();
            letSleep();
            return;
        }
        show(ringing.values().iterator().next());
    }

    @Override
    public void onDestroy() {
        sound.stop();
        if (running == this) running = null;
        super.onDestroy();
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
