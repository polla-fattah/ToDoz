package com.taskflow.geofence;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.media.MediaPlayer;
import android.media.RingtoneManager;
import android.media.ToneGenerator;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.util.Log;

import java.io.File;

/**
 * The noise of an alarm: the phone's alarm sound over and over on the alarm stream, vibration, and now and then the
 * task's title read aloud. Everything is on the phone, so it works without a connection. Use it on the main thread.
 *
 * The voice is first written to a file and played from here, not by the voice engine: since Android 17 an app in the
 * background is only heard if it runs a foreground service itself, which the engine does not.
 */
final class AlarmSound {
    static final long[] VIBRATION = {0, 700, 500};

    private static final long FIRST_SPEECH_MS = 3000;
    private static final long NEXT_SPEECH_MS = 20000;
    private static final int TIMES_SPOKEN = 4;
    private static final float DURING_A_CALL = 0.15f;

    private final Context context;
    private final AudioManager audio;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private MediaPlayer ring;
    private MediaPlayer voice;
    private ToneGenerator tone;
    private AudioFocusRequest focus;
    private TextToSpeech engine;
    private File speech;
    private int spoken;
    private boolean on;

    AlarmSound(Context context) {
        this.context = context.getApplicationContext();
        this.audio = (AudioManager) this.context.getSystemService(Context.AUDIO_SERVICE);
    }

    void start() {
        if (on) return;
        on = true;
        takeFocus();
        startRing();
        vibrate();
    }

    void stop() {
        on = false;
        handler.removeCallbacksAndMessages(null);
        release(ring);
        ring = null;
        release(voice);
        voice = null;
        if (tone != null) tone.release();
        tone = null;
        silenceEngine();
        Vibrator vibrator = (Vibrator) context.getSystemService(Context.VIBRATOR_SERVICE);
        if (vibrator != null) vibrator.cancel();
        if (audio != null && focus != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) audio.abandonAudioFocusRequest(focus);
        focus = null;
    }

    // --- the ringing ---------------------------------------------------------------------------------------------

    private float volume() {
        boolean calling = audio != null && (audio.getMode() == AudioManager.MODE_IN_CALL || audio.getMode() == AudioManager.MODE_IN_COMMUNICATION);
        return calling ? DURING_A_CALL : 1f;
    }

    private void takeFocus() {
        if (audio == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        // Music and navigation go quiet for a moment. The alarm rings whether or not this is granted.
        focus = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT).setAudioAttributes(AlarmNotifications.alarmAudio()).build();
        audio.requestAudioFocus(focus);
    }

    private void startRing() {
        for (int type : new int[] {RingtoneManager.TYPE_ALARM, RingtoneManager.TYPE_RINGTONE, RingtoneManager.TYPE_NOTIFICATION}) {
            Uri sound = RingtoneManager.getDefaultUri(type);
            if (sound == null) continue;
            MediaPlayer player = new MediaPlayer();
            try {
                player.setAudioAttributes(AlarmNotifications.alarmAudio());
                player.setDataSource(context, sound);
                player.setLooping(true);
                player.prepare();
                player.setVolume(volume(), volume());
                player.start();
                ring = player;
                return;
            } catch (Exception e) { // no such sound, or it is on a card that is gone
                Log.w(AlarmScheduler.TAG, "cannot play sound " + type + ": " + e);
                player.release();
            }
        }
        beep();
    }

    /** The last resort on a phone without a usable sound: beeps made by Android. */
    private void beep() {
        if (!on || ring != null) return;
        try {
            if (tone == null) tone = new ToneGenerator(AudioManager.STREAM_ALARM, ToneGenerator.MAX_VOLUME);
            if (voice == null) tone.startTone(ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD, 1000);
        } catch (RuntimeException e) {
            Log.w(AlarmScheduler.TAG, "cannot beep: " + e);
            return;
        }
        handler.postDelayed(this::beep, 1800);
    }

    @SuppressWarnings("deprecation")
    private void vibrate() {
        Vibrator vibrator = (Vibrator) context.getSystemService(Context.VIBRATOR_SERVICE);
        if (vibrator == null || !vibrator.hasVibrator()) return;
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator.vibrate(VibrationEffect.createWaveform(VIBRATION, 0), AlarmNotifications.alarmAudio());
            } else {
                vibrator.vibrate(VIBRATION, 0, AlarmNotifications.alarmAudio());
            }
        } catch (RuntimeException e) {
            Log.w(AlarmScheduler.TAG, "cannot vibrate: " + e);
        }
    }

    // --- the voice -----------------------------------------------------------------------------------------------

    /** Reads [text] aloud between the ringing, a few times. Without a voice on the phone the alarm just rings. */
    void speak(String text) {
        if (!on) return;
        handler.removeCallbacks(speakNow);
        release(voice);
        voice = null;
        silenceEngine();
        spoken = 0;
        speech = new File(context.getCacheDir(), "alarm-speech.wav");
        final File file = speech;
        engine = new TextToSpeech(context, status -> handler.post(() -> {
            if (!on || engine == null || status != TextToSpeech.SUCCESS) return;
            engine.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                @Override
                public void onStart(String id) {}

                @Override
                public void onDone(String id) {
                    handler.post(() -> {
                        if (on && speech == file) handler.postDelayed(speakNow, FIRST_SPEECH_MS);
                    });
                }

                @Override
                public void onError(String id) {
                    Log.w(AlarmScheduler.TAG, "the voice could not read the title");
                }
            });
            engine.synthesizeToFile(text, null, file, "alarm");
        }));
    }

    private final Runnable speakNow = new Runnable() {
        @Override
        public void run() {
            if (!on || speech == null) return;
            MediaPlayer player = new MediaPlayer();
            try {
                player.setAudioAttributes(new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build());
                player.setDataSource(speech.getPath());
                player.prepare();
                player.setVolume(volume(), volume());
                player.setOnCompletionListener(p -> spokeOnce());
                player.setOnErrorListener((p, what, extra) -> {
                    spokeOnce();
                    return true;
                });
                if (ring != null) ring.pause();
                voice = player;
                player.start();
            } catch (Exception e) {
                Log.w(AlarmScheduler.TAG, "cannot play the voice: " + e);
                player.release();
                voice = null;
                if (ring != null) ring.start();
            }
        }
    };

    private void spokeOnce() {
        release(voice);
        voice = null;
        if (!on) return;
        if (ring != null) ring.start();
        if (++spoken < TIMES_SPOKEN) handler.postDelayed(speakNow, NEXT_SPEECH_MS);
    }

    private void silenceEngine() {
        if (engine != null) engine.shutdown();
        engine = null;
        if (speech != null) speech.delete();
        speech = null;
    }

    private static void release(MediaPlayer player) {
        if (player != null) player.release();
    }
}
