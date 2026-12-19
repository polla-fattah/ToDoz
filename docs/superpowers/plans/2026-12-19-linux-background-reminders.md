# Linux background reminders Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Time reminders and the daily digest appear on Linux while ToDoz is closed, through a per-user systemd timer.

**Architecture:** The app writes its reminder queue to `reminders.tsv`; a one-minute user timer runs `notify-due.sh`, which shows what is due unless the app's `heartbeat` file is fresh, and records shown keys in `shown.txt`. A small installer class writes/removes the five files and runs `systemctl --user`. `NotificationService` (Linux only) feeds it on every sync and tick.

**Tech Stack:** Dart/Flutter, POSIX sh, systemd user units, `notify-send` (fallback `gdbus`).

**Spec:** `docs/superpowers/specs/2026-12-19-linux-background-reminders-design.md` (builds on `2026-12-19-linux-reminders-design.md`).

## Global Constraints

- Linux only; Android and Windows behaviour unchanged.
- Files in the app data folder (`getApplicationSupportDirectory()`): `reminders.tsv`, `shown.txt`, `heartbeat`, `notify-due.sh`. Unit files in `~/.config/systemd/user/`: `todoz-reminders.service` (oneshot), `todoz-reminders.timer` (every minute).
- The script exits at once if `heartbeat` is under 90 s old; shows a line only if due now and at most 2 minutes late, once; key format `<id>@<epoch milliseconds>` (same as `QueuedNotification.key`).
- If `/opt/todoz/todoz` is missing the script disables the timer and deletes its own files.
- Setting key `linuxBackground`: absent = on, `off` = off. Default on.
- No Complete/Snooze/click on these notifications. Titles and bodies have tabs and newlines replaced by spaces.
- `.deb`: add `Recommends: libnotify-bin`.

## Review Focus

- A title with a tab, newline, quote or `$(...)` in it: shown as plain text, never run by the shell.
- App closed, then reopened one minute after the helper showed a reminder: not shown a second time.
- The app is running (fresh heartbeat): the helper shows nothing.
- No systemd (or `systemctl` fails): switch reports unavailable, app keeps step 1 behaviour, no crash.
- Switching off deletes every file and disables the timer; switching on again recreates them.

---

### Task 1: File formats and the shell script

**Files:**
- Create: `lib/platform/linux_background.dart`
- Create: `test/linux_background_test.dart`

**Interfaces:**
- Produces: `String renderSchedule(Iterable<QueuedNotification> items)` (one line per item: `key\tepochSeconds\ttitle\tbody`, sanitised); `Set<String> parseShown(String text)` (keys, one per line, blank lines ignored); `const String notifyDueScript` (the POSIX sh text, takes the data dir as `$1`); `String serviceUnit(String scriptPath)`; `const String timerUnit`.

- [ ] **Step 1: Write failing tests** in `test/linux_background_test.dart`: `renderSchedule` turns `title: "a\tb\nc"` into `a b c`; keeps key and epoch seconds; skips the digest's null task (digest items still written); `parseShown('x@1\n\ny@2\n')` equals `{'x@1','y@2'}`; `serviceUnit('/p/s.sh')` contains `Type=oneshot` and `ExecStart=/bin/sh /p/s.sh`; `timerUnit` contains `OnCalendar=minutely` and `AccuracySec=1s`.
- [ ] **Step 2: Run** `flutter test test/linux_background_test.dart` → fails (file missing).
- [ ] **Step 3: Implement** the functions above. The script reads `$1/reminders.tsv`, applies the heartbeat / due / grace / shown rules from Global Constraints, shows with `notify-send -a ToDoz -i dev.polla.todoz -- "$title" "$body"` (else `gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.Notify ...`), appends the key to `shown.txt`, and drops `shown.txt` lines older than a day.
- [ ] **Step 4: Add a Linux-only test group** (skipped when `!Platform.isLinux`) that runs the script with `sh` in a temp dir and a fake `notify-send` on `PATH` that appends its arguments to a file: (a) a due line is shown once even if the script runs twice; (b) a line 5 minutes late is not shown; (c) a fresh `heartbeat` shows nothing; (d) title `$(touch /tmp/pwned)` appears literally and creates no file; (e) a line shown earlier (key already in `shown.txt`) is not shown.
- [ ] **Step 5: Run** the tests on Windows (Linux group skipped) and in Ubuntu → pass. **Commit.**

### Task 2: The installer

**Files:**
- Modify: `lib/platform/linux_background.dart`
- Test: `test/linux_background_test.dart`

**Interfaces:**
- Consumes: Task 1 functions and units.
- Produces: `typedef CommandRunner = Future<bool> Function(String exe, List<String> args)`; `class LinuxBackground { LinuxBackground({required Directory dataDir, required Directory unitDir, CommandRunner? run, bool Function()? hasSystemd}); Future<bool> enable(); Future<void> disable(); Future<void> writeSchedule(Iterable<QueuedNotification> items); Future<void> beat(); Future<Set<String>> shownKeys(); bool get installed; }`

- [ ] **Step 1: Write failing tests** with temp dirs and a fake `run` that records calls: `enable()` writes the script and both units, runs `systemctl --user daemon-reload` then `enable --now todoz-reminders.timer`, returns true; `enable()` returns false and writes nothing when `hasSystemd()` is false or `run` returns false; `disable()` runs `disable --now`, deletes all five files and the units; `writeSchedule` + `shownKeys` round-trip; `beat()` updates `heartbeat` mtime; `installed` reflects the timer file.
- [ ] **Step 2: Run** → fail. **Step 3: Implement** (default `run` uses `Process.run`; default `hasSystemd` checks `/run/systemd/system` exists). **Step 4: Run** → pass. **Commit.**

### Task 3: Wire into the app and Settings

**Files:**
- Modify: `lib/platform/notification_service.dart`, `lib/ui/notification_controls.dart`, `lib/ui/settings_screen.dart`
- Test: `test/linux_background_wiring_test.dart`

**Interfaces:**
- Consumes: `LinuxBackground` (Task 2).
- Produces: `NotificationControls` gains `bool get backgroundAvailable` (default false) and `Future<bool> setBackground(bool on)` (default returns false) and `Future<bool> get backgroundOn`; Linux `NotificationService` implements them using setting `linuxBackground`.

- [ ] **Step 1: Write failing tests** against a small seam: `NotificationService` takes an optional `LinuxBackground? background` (so tests inject one with a fake runner) and exposes `linuxSyncForTest`-free behaviour via public `sync()`: with the setting absent, `init()` on a (faked-Linux) service calls `enable()`; with `linuxBackground = off`, it calls `disable()`; each `sync()` writes the schedule; each tick beats; keys from `shownKeys()` are marked shown in the queue (add `ReminderQueue.markShown(String key)` with a test in `linux_reminders_test.dart`: a marked key is not returned by `takeDue`).
- [ ] **Step 2: Run** → fail. **Step 3: Implement** the wiring and a Linux-only `SwitchListTile` "Show reminders when ToDoz is closed" in the reminders section of Settings (subtitle explains: runs a small timer in your account, no background app, plain notifications without buttons; shows "Not available on this system" when `backgroundAvailable` is false). Update the existing Linux permission-tile text. **Step 4: Run** the full suite and `flutter analyze` → pass. **Commit.**

### Task 4: Prove it in Ubuntu, package, publish

**Files:**
- Modify: `linux/packaging` unused; `mkdeb.sh` in the scratchpad (add `Recommends: libnotify-bin`, version `1.0.0-6`), `landing/index.html`, `landing/help.html`, `docs` notes.

- [ ] **Step 1:** Build in Ubuntu, seed a snoozed reminder due in 90 s, run ToDoz for 20 s so it installs the timer and writes the schedule, **close it**, wait past the due time with the fake notification server from the earlier test running: expect one `NOTIFY` line and no second one after reopening ToDoz. Then switch off (setting `linuxBackground=off`, run ToDoz) and expect `systemctl --user list-timers` to no longer list `todoz-reminders`.
- [ ] **Step 2:** Update the Linux card and `#install-linux` wording (reminders also appear when ToDoz is closed, without buttons; needs systemd). **Step 3:** Rebuild the `.deb`, check it, ask the owner before upload and deploy.

---
Self-review: spec coverage — files and script (T1), installer and removal (T2), default-on switch, heartbeat, shown-key dedup (T3), systemd-missing path (T2 and T3), docs and package (T4). Types consistent: `QueuedNotification.key`, `LinuxBackground`, `CommandRunner` named the same throughout.
