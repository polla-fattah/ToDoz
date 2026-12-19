import 'linux_reminders.dart';

/// Linux reminders while ToDoz is closed: the app writes what is coming up to a small file, and a systemd *user*
/// timer runs a short shell script every minute that shows what is due. Nothing stays running in between, and
/// nothing is installed outside the user's own home folder. This file holds the pure parts (formats, script and
/// unit text); [LinuxBackground] puts them on disk.

const reminderTimerName = 'todoz-reminders.timer';
const reminderServiceName = 'todoz-reminders.service';

String _oneLine(String s) => s.replaceAll(RegExp(r'[\t\r\n]'), ' ');

/// The schedule file: one line per reminder, `key<TAB>epoch seconds<TAB>title<TAB>body`.
/// Tabs and line breaks in the text become spaces so a reminder is always exactly one line.
String renderSchedule(Iterable<QueuedNotification> items) {
  final b = StringBuffer();
  for (final i in items) {
    final title = _oneLine(i.title);
    b.write('${i.key}\t${i.at.millisecondsSinceEpoch ~/ 1000}\t${title.isEmpty ? 'Reminder' : title}\t${_oneLine(i.body)}\n');
  }
  return b.toString();
}

/// The keys in the record of reminders the helper has already shown (`key<TAB>epoch seconds` per line).
Set<String> parseShown(String text) => {
      for (final l in text.split('\n'))
        if (l.trim().isNotEmpty) l.split('\t').first,
    };

/// The service: runs the script once with the data folder as its argument.
String serviceUnit(String scriptPath, String dataDir) => '''
[Unit]
Description=ToDoz reminders while the app is closed

[Service]
Type=oneshot
ExecStart=/bin/sh "$scriptPath" "$dataDir"
''';

/// The timer: every minute, on the minute.
const timerUnit = '''
[Unit]
Description=Show ToDoz reminders every minute

[Timer]
OnCalendar=minutely
AccuracySec=1s

[Install]
WantedBy=timers.target
''';

String _shellQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

/// The helper script (POSIX `sh`). [appPath] is where this install of ToDoz lives: if it is gone (the package was
/// removed) the helper switches itself off and deletes its files, so nothing is left behind.
String notifyDueScript(String appPath) => '''
#!/bin/sh
# Written by ToDoz. Shows reminders that are due while ToDoz is closed. Safe to delete; ToDoz recreates it.
dir="\$1"
[ -n "\$dir" ] && [ -d "\$dir" ] || exit 0
app=${_shellQuote(appPath)}
cfg="\${XDG_CONFIG_HOME:-\$HOME/.config}/systemd/user"

if [ ! -e "\$app" ]; then
  systemctl --user disable --now todoz-reminders.timer >/dev/null 2>&1
  rm -f "\$cfg/todoz-reminders.timer" "\$cfg/todoz-reminders.service"
  rm -f "\$dir/reminders.tsv" "\$dir/shown.txt" "\$dir/heartbeat" "\$dir/notify-due.sh"
  rmdir "\$dir" 2>/dev/null
  systemctl --user daemon-reload >/dev/null 2>&1
  exit 0
fi

now=\$(date +%s)
# ToDoz is running and shows its own reminders.
if [ -f "\$dir/heartbeat" ]; then
  beat=\$(stat -c %Y "\$dir/heartbeat" 2>/dev/null || echo 0)
  [ \$((now - beat)) -lt 90 ] && exit 0
fi
[ -f "\$dir/reminders.tsv" ] || exit 0

show() {
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -a ToDoz -i dev.polla.todoz -- "\$1" "\$2"
  elif command -v gdbus >/dev/null 2>&1; then
    gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \\
      --method org.freedesktop.Notifications.Notify ToDoz 0 dev.polla.todoz "\$1" "\$2" '[]' '{}' -1 >/dev/null
  else
    return 1
  fi
}

tab=\$(printf '\\t')
while IFS="\$tab" read -r key at title body; do
  [ -n "\$key" ] || continue
  case "\$at" in ''|*[!0-9]*) continue ;; esac
  [ "\$at" -le "\$now" ] || continue
  [ \$((now - at)) -le 120 ] || continue
  if [ -f "\$dir/shown.txt" ] && cut -f1 "\$dir/shown.txt" | grep -qxF -- "\$key"; then continue; fi
  if show "\$title" "\$body"; then
    printf '%s\\t%s\\n' "\$key" "\$now" >> "\$dir/shown.txt"
  fi
done < "\$dir/reminders.tsv"

# Forget what was shown more than a day ago.
if [ -f "\$dir/shown.txt" ]; then
  awk -F'\\t' -v c=\$((now - 86400)) '\$2 >= c' "\$dir/shown.txt" > "\$dir/shown.tmp" && mv "\$dir/shown.tmp" "\$dir/shown.txt"
fi
exit 0
''';
