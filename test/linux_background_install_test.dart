import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/platform/linux_background.dart';
import 'package:taskflow/platform/linux_reminders.dart';

void main() {
  late Directory root;
  late Directory data;
  late Directory units;
  late List<String> calls;
  var runOk = true;
  var systemd = true;

  LinuxBackground make() => LinuxBackground(
        dataDir: data,
        unitDir: units,
        appPath: '/opt/todoz/todoz',
        run: (exe, args) async {
          calls.add('$exe ${args.join(' ')}');
          return runOk;
        },
        hasSystemd: () => systemd,
      );

  File f(Directory d, String name) => File('${d.path}/$name');

  setUp(() {
    root = Directory.systemTemp.createTempSync('todoz_inst');
    data = Directory('${root.path}/data');
    units = Directory('${root.path}/units');
    calls = [];
    runOk = true;
    systemd = true;
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('enable writes the script and both units and starts the timer', () async {
    final bg = make();
    expect(bg.installed, isFalse);
    expect(await bg.enable(), isTrue);
    expect(f(data, 'notify-due.sh').readAsStringSync(), contains("app='/opt/todoz/todoz'"));
    expect(f(units, reminderServiceName).readAsStringSync(), contains('Type=oneshot'));
    expect(f(units, reminderServiceName).readAsStringSync(), contains(f(data, 'notify-due.sh').path));
    expect(f(units, reminderTimerName).readAsStringSync(), contains('OnCalendar=minutely'));
    expect(calls, ['systemctl --user daemon-reload', 'systemctl --user enable --now $reminderTimerName']);
    expect(bg.installed, isTrue);
  });

  test('enable again with nothing changed runs no commands', () async {
    final bg = make();
    await bg.enable();
    calls.clear();
    expect(await bg.enable(), isTrue);
    expect(calls, isEmpty);
  });

  test('enable again after the script changed rewrites it', () async {
    final bg = make();
    await bg.enable();
    f(data, 'notify-due.sh').writeAsStringSync('old script');
    calls.clear();
    expect(await bg.enable(), isTrue);
    expect(f(data, 'notify-due.sh').readAsStringSync(), contains("app='/opt/todoz/todoz'"));
  });

  test('without systemd it says no and writes nothing', () async {
    systemd = false;
    final bg = make();
    expect(bg.available, isFalse);
    expect(await bg.enable(), isFalse);
    expect(data.existsSync(), isFalse);
    expect(units.existsSync(), isFalse);
    expect(calls, isEmpty);
  });

  test('if systemctl fails it says no and leaves nothing behind', () async {
    runOk = false;
    final bg = make();
    expect(await bg.enable(), isFalse);
    expect(bg.installed, isFalse);
    expect(units.existsSync() ? units.listSync() : [], isEmpty);
    expect(data.existsSync() ? data.listSync() : [], isEmpty);
  });

  test('disable stops the timer and deletes every file', () async {
    final bg = make();
    await bg.enable();
    await bg.writeSchedule([QueuedNotification(id: 1, at: DateTime.now(), title: 't', body: 'b')]);
    await bg.beat();
    f(data, 'shown.txt').writeAsStringSync('k@1\t5\n');
    calls.clear();
    await bg.disable();
    expect(calls.first, 'systemctl --user disable --now $reminderTimerName');
    expect(data.existsSync() ? data.listSync() : [], isEmpty);
    expect(units.existsSync() ? units.listSync() : [], isEmpty);
    expect(bg.installed, isFalse);
  });

  test('disable when nothing is installed is harmless', () async {
    await make().disable();
  });

  test('the schedule is written and the shown keys are read back', () async {
    final bg = make();
    await bg.writeSchedule([QueuedNotification(id: 3, at: DateTime.fromMillisecondsSinceEpoch(1797645932000), title: 'Buy milk', body: 'x')]);
    expect(f(data, 'reminders.tsv').readAsStringSync(), '3@1797645932000\t1797645932\tBuy milk\tx\n');
    expect(await bg.shownKeys(), isEmpty);
    f(data, 'shown.txt').writeAsStringSync('3@1797645932000\t1797645940\n');
    expect(await bg.shownKeys(), {'3@1797645932000'});
  });

  test('beat makes the heartbeat file fresh', () async {
    final bg = make();
    await bg.beat();
    final hb = f(data, 'heartbeat')..setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 10)));
    await bg.beat();
    expect(DateTime.now().difference(hb.lastModifiedSync()).inSeconds, lessThan(5));
  });
}
