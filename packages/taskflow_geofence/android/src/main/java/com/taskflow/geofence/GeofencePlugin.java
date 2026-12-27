package com.taskflow.geofence;

import android.content.Context;
import android.content.Intent;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;

import androidx.annotation.NonNull;

import java.util.HashMap;
import java.util.Map;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Channel "taskflow/geofence" for the app (and for the job that runs while it is closed):
 *  set(json)  watch exactly these places (a JSON list), replacing what was watched; answers null or why not
 *  status()   what is allowed and how many places are watched
 * Channel "taskflow/alarm", for reminders that ring:
 *  set(json)  ring at exactly these times (a JSON list), replacing what was set; answers null or why not
 *  status()   what is allowed
 *  allowFullScreen()  opens the phone's page where the alarm screen is allowed
 *  test(speak)        rings a sample alarm
 */
public class GeofencePlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
    private MethodChannel channel;
    private MethodChannel alarms;
    private Context context;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "taskflow/geofence");
        channel.setMethodCallHandler(this);
        alarms = new MethodChannel(binding.getBinaryMessenger(), "taskflow/alarm");
        alarms.setMethodCallHandler(this::onAlarmCall);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        if (channel != null) channel.setMethodCallHandler(null);
        channel = null;
        if (alarms != null) alarms.setMethodCallHandler(null);
        alarms = null;
    }

    private void onAlarmCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        switch (call.method) {
            case "set":
                result.success(AlarmScheduler.set(context, call.arguments instanceof String ? (String) call.arguments : "[]"));
                break;
            case "status":
                result.success(alarmStatus());
                break;
            case "allowFullScreen":
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    context.startActivity(new Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:" + context.getPackageName()))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                }
                result.success(null);
                break;
            case "test":
                AlarmService.ring(context, new Alarm(Alarm.TEST, "This is a test alarm", "Your alarm reminders will look and sound like this", Boolean.TRUE.equals(call.arguments)));
                result.success(null);
                break;
            default:
                result.notImplemented();
        }
    }

    private Map<String, Object> alarmStatus() {
        AlarmNotifications.createChannels(context);
        NotificationManager manager = AlarmNotifications.manager(context);
        AudioManager audio = (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
        boolean shown = manager != null && (Build.VERSION.SDK_INT < Build.VERSION_CODES.N || manager.areNotificationsEnabled());
        if (shown && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel ringing = manager.getNotificationChannel(AlarmNotifications.RINGING);
            shown = ringing == null || ringing.getImportance() != NotificationManager.IMPORTANCE_NONE;
        }
        Map<String, Object> m = new HashMap<>();
        m.put("notifications", shown);
        m.put("exact", AlarmScheduler.canBeExact(context));
        m.put("fullScreen", manager != null && (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE || manager.canUseFullScreenIntent()));
        m.put("audible", audio == null || audio.getStreamVolume(AudioManager.STREAM_ALARM) > 0);
        return m;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        switch (call.method) {
            case "set": {
                Object arg = call.arguments;
                String json = arg instanceof String ? (String) arg : "[]";
                GeofenceController.set(context, json, error -> result.success(error));
                break;
            }
            case "simulate": {
                // A test: show what would be shown on arriving at or leaving a place (the Places screen's test button).
                String placeId = call.argument("placeId");
                String kind = call.argument("kind");
                if (placeId == null || kind == null) {
                    result.error("bad_args", "placeId and kind are needed", null);
                    break;
                }
                result.success(GeofenceReceiver.fire(context, placeId, kind, true));
                break;
            }
            case "status": {
                Map<String, Object> m = new HashMap<>();
                m.put("playServices", GeofenceController.playServicesAvailable(context));
                m.put("fine", GeofenceController.hasFineLocation(context));
                m.put("background", GeofenceController.hasBackgroundLocation(context));
                m.put("watching", GeofenceController.watchedCount(context));
                m.put("result", GeofenceController.lastResult(context));
                result.success(m);
                break;
            }
            default:
                result.notImplemented();
        }
    }
}
