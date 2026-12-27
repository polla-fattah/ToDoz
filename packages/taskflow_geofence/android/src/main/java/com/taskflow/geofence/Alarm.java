package com.taskflow.geofence;

import android.content.Intent;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import org.json.JSONException;
import org.json.JSONObject;

/** A task's reminder that rings: which task, what to show, and whether to read the title aloud. */
final class Alarm {
    /** The task id of the sample alarm from Settings: answering it changes no task. */
    static final String TEST = "test-alarm";

    final String taskId;
    final String title;
    final String body;
    final boolean speak;

    Alarm(@NonNull String taskId, @NonNull String title, @NonNull String body, boolean speak) {
        this.taskId = taskId;
        this.title = title;
        this.body = body;
        this.speak = speak;
    }

    boolean isTest() {
        return TEST.equals(taskId);
    }

    /** The same task always has the same notification, so it can ring only once at a time. */
    int notificationId() {
        return ("alarm|" + taskId).hashCode();
    }

    Intent writeTo(Intent intent) {
        return intent.putExtra("taskId", taskId).putExtra("title", title).putExtra("body", body).putExtra("speak", speak);
    }

    @Nullable
    static Alarm from(@Nullable Intent intent) {
        String id = intent == null ? null : intent.getStringExtra("taskId");
        if (id == null || id.isEmpty()) return null;
        String title = intent.getStringExtra("title");
        String body = intent.getStringExtra("body");
        return new Alarm(id, title == null ? "" : title, body == null ? "" : body, intent.getBooleanExtra("speak", false));
    }

    static Alarm from(JSONObject json) {
        return new Alarm(json.optString("taskId"), json.optString("title"), json.optString("body"), json.optBoolean("speak"));
    }

    JSONObject toJson(int id, long at) throws JSONException {
        return new JSONObject().put("id", id).put("at", at).put("taskId", taskId).put("title", title).put("body", body).put("speak", speak);
    }
}
