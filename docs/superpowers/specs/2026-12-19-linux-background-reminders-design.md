# Linux reminders, step 2: while ToDoz is closed

Status: approved by the owner on 2026-12-19, with the switch **on by default**. Builds on `2026-12-19-linux-reminders-design.md` (step 1).

## Why
Step 1 shows reminders only while ToDoz is running. Windows and Android show them with the app closed, so a Linux
user who closes ToDoz silently misses reminders.

## Goals
- Time reminders and the daily digest appear on Linux with ToDoz closed, as ordinary desktop notifications.
- No ToDoz process stays running in the background. Nothing is installed outside the user's own home folder.
- The user can see it and switch it off in Settings, which also removes everything it created.
- Never two notifications for one reminder (the app's own tick in step 1 and the helper must not both fire).

## Non-goals
- Complete / Snooze buttons and click-to-open on these notifications (a closed app cannot act on them). Plain text only.
- Location reminders on Linux. Systems without systemd (they keep step 1 behaviour).
- Reminders for a computer that is switched off or asleep at the time (same rule as step 1: more than 2 minutes late is skipped).

## Approaches considered
1. **Schedule file + one per-minute systemd user timer (chosen).** The app writes the next reminders to a small text
   file whenever it syncs. A user timer runs a tiny shell script every minute that shows what is due. One timer, no
   per-reminder units, survives reboot, trivial to remove.
2. One systemd timer per reminder (48 units): lots of files to create, rewrite and clean on every sync.
3. A resident helper process / tray app: always running, a second thing to keep alive. Against "nothing running".

## Design
- Files, all in ToDoz's own data folder (`~/.local/share/dev.polla.todoz/`) except the two unit files in
  `~/.config/systemd/user/`:
  `reminders.tsv` (key, due time, title, body), `shown.txt`, `heartbeat`, `notify-due.sh`,
  `todoz-reminders.service` (oneshot, runs the script) and `todoz-reminders.timer` (every minute).
- App, every sync: rewrites `reminders.tsv` from the same queue as step 1 (titles and bodies cleaned of tabs and
  newlines). Every 30-second tick: touches `heartbeat`.
- Script, every minute: exits at once if `heartbeat` is under 90 s old (the app is running and shows them itself).
  Otherwise shows each line that is due now and at most 2 minutes late, once (recorded in `shown.txt`), using
  `notify-send` (falls back to `gdbus` when it is missing). If `/opt/todoz` is gone (package removed) it disables the
  timer and deletes its own files.
- App on sync: reads `shown.txt`, so a reminder the helper already showed is not shown again when ToDoz opens.
- Settings (Linux only): "Show reminders when ToDoz is closed" switch. Switching it on writes the files and runs
  `systemctl --user enable --now`; off runs `disable --now` and deletes them. If systemd is missing the switch says so
  and stays off.
- `.deb`: `Recommends: libnotify-bin`. Docs and Settings text updated to match.

## Decided by the owner
The Settings switch is **on by default**: the first time ToDoz runs on a Linux with systemd it installs the timer. It is
visible and reversible in Settings. Setting key `linuxBackground`; absent means on, `off` means off.

## Left to the builder (own calls)
Script is POSIX `sh`; notification icon is `dev.polla.todoz`; schedule keeps the same 48 reminders plus 7 digests as step 1.
