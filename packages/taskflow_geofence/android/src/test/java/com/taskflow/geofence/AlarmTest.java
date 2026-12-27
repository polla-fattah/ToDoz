package com.taskflow.geofence;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.robolectric.Shadows.shadowOf;

import android.Manifest;
import android.app.AlarmManager;
import android.app.Application;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;

import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.android.controller.ServiceController;
import org.robolectric.annotation.Config;
import org.robolectric.shadows.ShadowAlarmManager;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

/**
 * The alarm code against a simulated Android: what is scheduled, what a ringing alarm shows, and what its buttons do.
 * Whether it is heard, and whether the screen opens over the lock screen, only a real phone can tell.
 */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35)
public class AlarmTest {
    private Application app;
    private NotificationManager notifications;

    @Before
    public void setUp() {
        app = RuntimeEnvironment.getApplication();
        notifications = (NotificationManager) app.getSystemService(Context.NOTIFICATION_SERVICE);
        AlarmService.ringing.clear();
        ShadowAlarmManager.setCanScheduleExactAlarms(true);
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS);
    }

    @After
    public void tearDown() {
        AlarmService.ringing.clear();
    }

    private static JSONObject alarm(int id, long at, String task) throws Exception {
        return new Alarm(task, "Buy medicine", "At 10:00", false).toJson(id, at);
    }

    private List<ShadowAlarmManager.ScheduledAlarm> scheduled() {
        return shadowOf((AlarmManager) app.getSystemService(Context.ALARM_SERVICE)).getScheduledAlarms();
    }

    private void set(JSONObject... alarms) {
        JSONArray list = new JSONArray();
        for (JSONObject a : alarms) list.put(a);
        assertNull(AlarmScheduler.set(app, list.toString()));
    }

    private void receive(Intent intent) {
        new AlarmReceiver().onReceive(app, intent);
    }

    private void fire(int id) {
        receive(new Intent(AlarmReceiver.FIRE).putExtra("id", id));
    }

    /** Starts the service the way Android would after startForegroundService. */
    private ServiceController<AlarmService> startService() {
        Intent start = shadowOf(app).getNextStartedService();
        assertNotNull("the alarm service was asked to start", start);
        assertEquals(AlarmService.class.getName(), start.getComponent().getClassName());
        return Robolectric.buildService(AlarmService.class, start).create().startCommand(0, 1);
    }

    private List<String> toldApp() {
        List<String> uris = new ArrayList<>();
        for (Intent i : shadowOf(app).getBroadcastIntents()) {
            if ("es.antonborri.home_widget.action.BACKGROUND".equals(i.getAction())) uris.add(i.getDataString());
        }
        return uris;
    }

    // --- scheduling ----------------------------------------------------------------------------------------------

    @Test
    public void aNewListReplacesTheOldOne() throws Exception {
        long soon = System.currentTimeMillis() + 3_600_000;
        set(alarm(1, soon, "a"), alarm(2, soon + 1000, "b"));
        assertEquals(2, scheduled().size());
        assertNotNull("an alarm clock, which also rings while the phone dozes", scheduled().get(0).getAlarmClockInfo());
        set(alarm(2, soon + 1000, "b"));
        assertEquals(1, scheduled().size());
        assertEquals(1, AlarmScheduler.stored(app).length());
    }

    @Test
    public void anAlarmDueThisMomentIsNotLostToANewList() throws Exception {
        set(alarm(1, System.currentTimeMillis() - 1000, "a"));
        set();
        assertEquals(1, AlarmScheduler.stored(app).length());
    }

    @Test
    public void withoutExactAlarmsItIsStillScheduled() throws Exception {
        ShadowAlarmManager.setCanScheduleExactAlarms(false);
        set(alarm(1, System.currentTimeMillis() + 3_600_000, "a"));
        assertEquals(1, scheduled().size());
        assertNull(scheduled().get(0).getAlarmClockInfo());
    }

    @Test
    public void afterARestartTheAlarmsAreSetAgain() throws Exception {
        set(alarm(1, System.currentTimeMillis() + 3_600_000, "a"));
        scheduled().clear();
        ((AlarmManager) app.getSystemService(Context.ALARM_SERVICE)).cancel(PendingIntent.getBroadcast(app, 1,
                new Intent(app, AlarmReceiver.class).setAction(AlarmReceiver.FIRE), PendingIntent.FLAG_IMMUTABLE));
        receive(new Intent(Intent.ACTION_BOOT_COMPLETED));
        assertEquals(1, scheduled().size());
    }

    @Test
    public void aRemovedAlarmDoesNotRingAndAVeryLateOneIsShownAsMissed() throws Exception {
        fire(99);
        assertNull(shadowOf(app).getNextStartedService());
        set(alarm(1, System.currentTimeMillis() - 2 * AlarmScheduler.TOO_LATE_MS, "a"));
        fire(1);
        assertNull(shadowOf(app).getNextStartedService());
        assertEquals(AlarmNotifications.MISSED, shadowOf(notifications).getAllNotifications().get(0).getChannelId());
    }

    // --- ringing -------------------------------------------------------------------------------------------------

    @Test
    public void aTimeThatCameRingsWithAFullScreenPageAndThreeAnswers() throws Exception {
        set(alarm(1, System.currentTimeMillis(), "a"));
        fire(1);
        ServiceController<AlarmService> service = startService();
        Notification n = shadowOf(service.get()).getLastForegroundNotification();
        assertEquals(Notification.CATEGORY_ALARM, n.category);
        assertEquals(Notification.VISIBILITY_PUBLIC, n.visibility);
        assertNotNull(n.fullScreenIntent);
        assertEquals(AlarmActivity.class.getName(), shadowOf(n.fullScreenIntent).getSavedIntent().getComponent().getClassName());
        assertEquals(3, n.actions.length);
        NotificationChannel channel = notifications.getNotificationChannel(n.getChannelId());
        assertEquals(NotificationManager.IMPORTANCE_HIGH, channel.getImportance());
        assertEquals("it rings once", 0, AlarmScheduler.stored(app).length());
    }

    @Test
    public void aPlaceThatWasReachedRingsForATaskInAlarmModeOnly() throws Exception {
        JSONObject place = new JSONObject().put("id", "p").put("name", "Ramada").put("tasks", new JSONArray()
                .put(new JSONObject().put("taskId", "a").put("title", "Buy medicine").put("trigger", "arrive").put("alarm", true).put("speak", true))
                .put(new JSONObject().put("taskId", "b").put("title", "Say hello").put("trigger", "arrive")));
        GeofenceController.prefs(app).edit().putString("places", new JSONArray().put(place).toString()).commit();
        assertEquals(2, GeofenceReceiver.fire(app, "p", "arrive", false));
        Intent start = shadowOf(app).getNextStartedService();
        assertEquals("a", start.getStringExtra("taskId"));
        assertEquals("You arrived at Ramada", start.getStringExtra("body"));
        assertTrue(start.getBooleanExtra("speak", false));
        assertNull(shadowOf(app).getNextStartedService());
        assertEquals(1, shadowOf(notifications).getAllNotifications().size());
    }

    @Test
    public void withoutTheServiceAndroidPlaysTheAlarmSoundItself() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false);
        AlarmService.ring(app, new Alarm("a", "Buy medicine", "You arrived at Ramada", false));
        assertNull(shadowOf(app).getNextStartedService());
        Notification n = shadowOf(notifications).getAllNotifications().get(0);
        assertTrue("the sound repeats", (n.flags & Notification.FLAG_INSISTENT) != 0);
        NotificationChannel channel = notifications.getNotificationChannel(n.getChannelId());
        assertEquals(NotificationManager.IMPORTANCE_HIGH, channel.getImportance());
        assertEquals(AudioAttributes.USAGE_ALARM, channel.getAudioAttributes().getUsage());
        assertNotNull(channel.getSound());
        assertNotNull(n.fullScreenIntent);
    }

    @Test
    public void withoutAnAnswerItStopsAndLeavesAMissedNotification() throws Exception {
        set(alarm(1, System.currentTimeMillis(), "a"));
        fire(1);
        ServiceController<AlarmService> service = startService();
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(AlarmService.RING_FOR_MS + 1000));
        assertTrue(AlarmService.ringing.isEmpty());
        assertTrue(shadowOf(service.get()).isStoppedBySelf());
        assertEquals(AlarmNotifications.MISSED, shadowOf(notifications).getAllNotifications().get(0).getChannelId());
    }

    // --- answering -----------------------------------------------------------------------------------------------

    private AlarmActivity ringOnScreen(ServiceController<AlarmService>[] out) throws Exception {
        set(alarm(1, System.currentTimeMillis(), "a"));
        fire(1);
        out[0] = startService();
        return Robolectric.buildActivity(AlarmActivity.class, screenIntent()).setup().get();
    }

    private Intent screenIntent() {
        return AlarmService.ringing.get("a").writeTo(new Intent(app, AlarmActivity.class));
    }

    private static void press(View root, String label) {
        if (root instanceof Button && label.contentEquals(((Button) root).getText())) root.performClick();
        else if (root instanceof ViewGroup) for (int i = 0; i < ((ViewGroup) root).getChildCount(); i++) press(((ViewGroup) root).getChildAt(i), label);
    }

    private AlarmActivity answer(String label) throws Exception {
        @SuppressWarnings("unchecked") ServiceController<AlarmService>[] service = new ServiceController[1];
        AlarmActivity screen = ringOnScreen(service);
        assertFalse(screen.isFinishing());
        press(screen.getWindow().getDecorView(), label);
        assertTrue("the screen closes", screen.isFinishing());
        assertTrue("the ringing ends", shadowOf(service[0].get()).isStoppedBySelf());
        return screen;
    }

    @Test
    public void doneCompletesTheTask() throws Exception {
        answer("Done");
        assertEquals(List.of("taskflow://complete?id=a"), toldApp());
    }

    @Test
    public void snoozeRingsAgainInTenMinutesEvenWithoutTheApp() throws Exception {
        long before = System.currentTimeMillis();
        answer("Snooze (10m)");
        JSONObject again = AlarmScheduler.stored(app).getJSONObject(0);
        assertEquals("a", again.getString("taskId"));
        assertTrue(Math.abs(again.getLong("at") - before - AlarmScheduler.SNOOZE_MS) < 5000);
        // The first alarm is still listed too: the test fired it by hand, where Android would have used it up.
        assertEquals(1, scheduled().stream().filter(x -> x.getTriggerAtMs() == again.optLong("at")).count());
        assertEquals(List.of("taskflow://snooze?id=a&until=" + again.getLong("at")), toldApp());
    }

    @Test
    public void dismissOnlySilencesIt() throws Exception {
        answer("Dismiss");
        assertEquals(List.of(), toldApp());
        assertEquals(0, AlarmScheduler.stored(app).length());
    }

    @Test
    public void twoAlarmsAtOnceAreAnsweredOneByOne() {
        AlarmService.ring(app, new Alarm("a", "Buy medicine", "x", false));
        Intent first = shadowOf(app).getNextStartedService();
        AlarmService.ring(app, new Alarm("b", "Call home", "x", false));
        Intent second = shadowOf(app).getNextStartedService();
        ServiceController<AlarmService> service = Robolectric.buildService(AlarmService.class, first).create().startCommand(0, 1).withIntent(second).startCommand(0, 2);
        AlarmReceiver.answer(app, AlarmReceiver.DISMISS, AlarmService.ringing.get("b"));
        assertFalse("the other one still rings", shadowOf(service.get()).isStoppedBySelf());
        AlarmReceiver.answer(app, AlarmReceiver.DISMISS, AlarmService.ringing.get("a"));
        assertTrue(shadowOf(service.get()).isStoppedBySelf());
    }

    @Test
    public void theTestAlarmChangesNoTask() {
        AlarmReceiver.answer(app, AlarmReceiver.DONE, new Alarm(Alarm.TEST, "t", "b", false));
        assertEquals(List.of(), toldApp());
    }
}
