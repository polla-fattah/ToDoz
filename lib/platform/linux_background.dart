import 'dart:io';

import '../data/repository.dart';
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
      --method org.freedesktop.Notifications.Notify -- ToDoz 0 dev.polla.todoz "\$1" "\$2" '[]' '{}' -1 >/dev/null
  else
    return 1
  fi
}

tab=\$(printf '\\t')
while IFS="\$tab" read -r key at title body; do
  [ -n "\$key" ] || continue
  case "\$at" in ''|*[!0-9]*) continue ;; esac
  [ "\$at" -le "\$now" ] || continue
  # A little longer than the app's own two minutes: the app's heartbeat may still look fresh for a minute after it closes.
  [ \$((now - at)) -le 180 ] || continue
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

/// Runs a command and says whether it worked.
typedef CommandRunner = Future<bool> Function(String exe, List<String> args);

Future<bool> _runCommand(String exe, List<String> args) async {
  try {
    return (await Process.run(exe, args)).exitCode == 0;
  } catch (_) {
    return false;
  }
}

bool _systemdPresent() => Directory('/run/systemd/system').existsSync();

/// Puts the pieces on disk and switches the user timer on and off. [dataDir] is ToDoz's own data folder,
/// [unitDir] is `~/.config/systemd/user`, [appPath] is where this install of ToDoz lives.
class LinuxBackground {
  LinuxBackground({
    required this.dataDir,
    required this.unitDir,
    required this.appPath,
    CommandRunner? run,
    bool Function()? hasSystemd,
  })  : _run = run ?? _runCommand,
        _hasSystemd = hasSystemd ?? _systemdPresent;

  final Directory dataDir;
  final Directory unitDir;
  final String appPath;
  final CommandRunner _run;
  final bool Function() _hasSystemd;

  File _data(String name) => File('${dataDir.path}/$name');
  File _unit(String name) => File('${unitDir.path}/$name');

  /// Whether this system can run the timer at all.
  bool get available => _hasSystemd();

  /// Whether the timer is installed (its unit file is there).
  bool get installed => _unit(reminderTimerName).existsSync();

  /// Installs (or brings up to date) the script, the units and the running timer. False, and nothing left behind,
  /// when there is no systemd or it refuses.
  Future<bool> enable() async {
    if (!available) return false;
    final wasInstalled = installed;
    final script = _data('notify-due.sh');
    var changed = !wasInstalled;
    try {
      dataDir.createSync(recursive: true);
      unitDir.createSync(recursive: true);
      changed |= _write(script, notifyDueScript(appPath));
      changed |= _write(_unit(reminderServiceName), serviceUnit(script.path, dataDir.path));
      changed |= _write(_unit(reminderTimerName), timerUnit);
    } on FileSystemException {
      await _deleteFiles();
      return false;
    }
    if (!changed) return true;
    final ok = await _run('systemctl', ['--user', 'daemon-reload']) && await _run('systemctl', ['--user', 'enable', '--now', reminderTimerName]);
    if (!ok && !wasInstalled) await _deleteFiles();
    return ok;
  }

  /// Switches the timer off and deletes everything this created.
  Future<void> disable() async {
    if (installed) await _run('systemctl', ['--user', 'disable', '--now', reminderTimerName]);
    await _deleteFiles();
    if (available) await _run('systemctl', ['--user', 'daemon-reload']);
  }

  /// Replaces the schedule file the helper reads.
  Future<void> writeSchedule(Iterable<QueuedNotification> items) async {
    dataDir.createSync(recursive: true);
    _write(_data('reminders.tsv'), renderSchedule(items));
  }

  /// Tells the helper the app is running (it then shows nothing itself).
  Future<void> beat() async {
    dataDir.createSync(recursive: true);
    _data('heartbeat').writeAsStringSync('');
  }

  /// The reminders the helper has already shown.
  Future<Set<String>> shownKeys() async {
    final f = _data('shown.txt');
    return f.existsSync() ? parseShown(f.readAsStringSync()) : <String>{};
  }

  /// Writes [text] unless the file already has exactly that. True if it wrote.
  bool _write(File f, String text) {
    if (f.existsSync() && f.readAsStringSync() == text) return false;
    f.writeAsStringSync(text);
    return true;
  }

  Future<void> _deleteFiles() async {
    for (final f in [
      _data('reminders.tsv'),
      _data('shown.txt'),
      _data('shown.tmp'),
      _data('heartbeat'),
      _data('notify-due.sh'),
      _unit(reminderServiceName),
      _unit(reminderTimerName),
    ]) {
      try {
        if (f.existsSync()) f.deleteSync();
      } on FileSystemException {
        // Already gone or not ours to remove.
      }
    }
    try {
      if (dataDir.existsSync() && dataDir.listSync().isEmpty) dataDir.deleteSync();
    } on FileSystemException {
      // Still has other files in it.
    }
  }
}

/// The user's choice (a setting, on unless it says `off`) joined to the installer. This is what the notification
/// service and the Settings switch talk to.
class BackgroundReminders {
  BackgroundReminders(this.repo, this.background);

  static const settingKey = 'linuxBackground';

  final Repo repo;
  final LinuxBackground background;

  bool get available => background.available;

  Future<bool> isOn() async => await repo.getSetting(settingKey) != 'off';

  /// Makes the system match the setting. True if the timer is running afterwards.
  Future<bool> apply() async {
    if (await isOn()) return background.enable();
    await background.disable();
    return false;
  }

  /// Saves the choice and applies it.
  Future<bool> setOn(bool on) async {
    await repo.setSetting(settingKey, on ? 'on' : 'off');
    return apply();
  }

  /// Hands the helper the reminders that are coming up (only while the timer is installed).
  Future<void> publish(Iterable<QueuedNotification> items) async {
    if (background.installed) await background.writeSchedule(items);
  }

  Future<void> beat() async {
    if (background.installed) await background.beat();
  }

  Future<Set<String>> shown() => background.shownKeys();
}
