package com.taskflow.geofence;

import android.app.Activity;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.media.AudioManager;
import android.os.Build;
import android.os.Bundle;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextClock;
import android.widget.TextView;

import androidx.annotation.Nullable;

/**
 * What an alarm shows over the lock screen: the time, the task, and three large buttons that can be hit without
 * looking for them. Plain Android views, so it is there at once and does not wait for the app to start.
 */
public class AlarmActivity extends Activity implements AlarmService.Watcher {
    private static final int BACKGROUND = 0xFF231918;
    private static final int TEXT = 0xFFF1DFDC;
    private static final int DIM = 0xFFC0A8A4;
    private static final int ACCENT = 0xFFFFB4AB;
    private static final int ON_ACCENT = 0xFF561E19;
    private static final int QUIET = 0xFF423432;

    private Alarm alarm;
    private TextView title;
    private TextView body;

    @Override
    @SuppressWarnings("deprecation")
    protected void onCreate(@Nullable Bundle state) {
        super.onCreate(state);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true);
            setTurnScreenOn(true);
        }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                | WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
                | WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON);
        setVolumeControlStream(AudioManager.STREAM_ALARM);
        setContentView(build());
        AlarmService.watch(this);
        open(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        open(intent);
    }

    private void open(Intent intent) {
        Alarm asked = Alarm.from(intent);
        // Android rang by itself and this process is new: the notification says what it is about.
        if (asked != null && AlarmService.ringing.isEmpty()) AlarmService.ringing.put(asked.taskId, asked);
        alarm = asked;
        changed();
    }

    /** Shows the alarm that is still ringing, if there is one (this one may have been answered elsewhere). */
    @Override
    public void changed() {
        if (alarm == null || !AlarmService.ringing.containsKey(alarm.taskId)) {
            if (AlarmService.ringing.isEmpty()) {
                finish();
                return;
            }
            alarm = AlarmService.ringing.values().iterator().next();
        }
        title.setText(alarm.title);
        body.setText(alarm.body);
    }

    private void answer(String action) {
        if (alarm != null) AlarmReceiver.answer(this, action, alarm);
    }

    @Override
    protected void onDestroy() {
        AlarmService.unwatch(this);
        super.onDestroy();
    }

    // --- the screen ----------------------------------------------------------------------------------------------

    private int dp(float v) {
        return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()));
    }

    private TextView text(TextView view, float sp, int color) {
        view.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        view.setTextColor(color);
        view.setGravity(Gravity.CENTER);
        return view;
    }

    private View build() {
        LinearLayout top = new LinearLayout(this);
        top.setOrientation(LinearLayout.VERTICAL);
        top.setGravity(Gravity.CENTER);
        top.addView(text(new TextClock(this), 28, DIM));
        title = text(new TextView(this), 34, TEXT);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setPadding(0, dp(28), 0, dp(12));
        top.addView(title);
        body = text(new TextView(this), 20, DIM);
        top.addView(body);

        ScrollView middle = new ScrollView(this); // a long title in large type may need the room
        middle.setFillViewport(true);
        middle.addView(top, new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setBackgroundColor(BACKGROUND);
        page.setFitsSystemWindows(true);
        LinearLayout inner = new LinearLayout(this);
        inner.setOrientation(LinearLayout.VERTICAL);
        inner.setPadding(dp(24), dp(24), dp(24), dp(24));
        inner.addView(middle, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        inner.addView(button("Done", ACCENT, ON_ACCENT, AlarmReceiver.DONE), size(84));
        inner.addView(button("Snooze (10m)", QUIET, TEXT, AlarmReceiver.SNOOZE), size(84));
        inner.addView(button("Dismiss", Color.TRANSPARENT, DIM, AlarmReceiver.DISMISS), size(68));
        page.addView(inner, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        return page;
    }

    private LinearLayout.LayoutParams size(int height) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(height));
        p.topMargin = dp(12);
        return p;
    }

    private Button button(String label, int fill, int color, String action) {
        Button b = new Button(this);
        b.setText(label);
        b.setAllCaps(false);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 24);
        b.setTextColor(color);
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(fill);
        shape.setCornerRadius(dp(28));
        GradientDrawable mask = new GradientDrawable();
        mask.setColor(Color.WHITE);
        mask.setCornerRadius(dp(28));
        b.setBackground(new RippleDrawable(ColorStateList.valueOf(0x33FFFFFF), shape, mask));
        b.setStateListAnimator(null);
        b.setOnClickListener(v -> answer(action));
        return b;
    }
}
