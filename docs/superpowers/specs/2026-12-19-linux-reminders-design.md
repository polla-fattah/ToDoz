# Linux reminders, step 1: while ToDoz is open

Approved by the owner on 2026-12-19 (step 1 only; step 2 is a separate decision).

## Why
Windows and Android hand every reminder to the operating system, which shows it on time. The Linux
notification library can only show a notification now; it cannot schedule one. So on Linux ToDoz must
keep the schedule itself.

## Goals
- Time reminders and the daily digest show on Linux while ToDoz is running, open or minimised.
- The notification has **Complete** and **Snooze 10 min** buttons; clicking the notification opens the task.
- Same rules as the other platforms: the shared `upcomingFires` decides what fires and when.

## Non-goals (step 2, not now)
- Reminders while ToDoz is closed (planned: per-user systemd timers).
- Location reminders on Linux.

## Anti-goals
- A reminder that fires twice, or that is lost because the schedule was rebuilt a moment before it was due.
- Any change to Android or Windows behaviour.

## Approaches considered
1. **In-app queue (chosen).** A small tested queue holds the next reminders; a 30-second tick shows the ones that
   are due. Works on every Linux desktop.
2. systemd timers only: fires when closed, but cannot offer working buttons and needs systemd. Kept for step 2.
3. A background helper process: heavy, a second thing to install and keep running.

## Design
- `ReminderQueue` (pure Dart, unit-tested, `lib/platform/linux_reminders.dart`): holds waiting notifications;
  `replace()` swaps the list and never brings back one already shown; `takeDue(now)` returns what is due, once.
  A reminder that is more than 2 minutes late (the app was closed or the computer asleep) is skipped, not shown.
- `NotificationService` on Linux: `sync()` builds the queue from `upcomingFires` (looking back 2 minutes so a
  reminder that fell due between two syncs is not lost) plus the next 7 daily digests, instead of `zonedSchedule`.
  A 30-second tick shows what is due and re-syncs every 6 hours.
- Buttons: `LinuxNotificationAction` Complete / Snooze, handled by the same `applyAction` as Windows.

## Left to the builder
Exact notification icon and wording (own call: the ToDoz theme icon, same titles and bodies as Windows).
