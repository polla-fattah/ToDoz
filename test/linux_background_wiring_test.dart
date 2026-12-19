import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/platform/linux_background.dart';
import 'package:taskflow/platform/linux_reminders.dart';

void main() {
  late Directory root;
  late AppDatabase db;
  late Repo repo;
  late List<String> calls;
  var systemd = true;

  BackgroundReminders make() => BackgroundReminders(
        repo,
        LinuxBackground(
          dataDir: Directory('${root.path}/data'),
          unitDir: Directory('${root.path}/units'),
          appPath: '/opt/todoz/todoz',
          run: (exe, args) async {
            calls.add('$exe ${args.join(' ')}');
            return true;
          },
          hasSystemd: () => systemd,
        ),
      );

  QueuedNotification item(int id) => QueuedNotification(id: id, at: DateTime.fromMillisecondsSinceEpoch(1797645932000), title: 'T$id', body: 'b');

  setUp(() {
    root = Directory.systemTemp.createTempSync('todoz_wire');
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db);
    calls = [];
    systemd = true;
  });

  tearDown(() async {
    await db.close();
    root.deleteSync(recursive: true);
  });

  test('it is on by default: with no setting, apply installs the timer', () async {
    final bg = make();
    expect(await bg.isOn(), isTrue);
    expect(await bg.apply(), isTrue);
    expect(calls, contains('systemctl --user enable --now $reminderTimerName'));
  });

  test('switched off, apply removes it', () async {
    final bg = make();
    await bg.apply();
    expect(await bg.setOn(false), isFalse);
    expect(await bg.isOn(), isFalse);
    expect(File('${root.path}/units/$reminderTimerName').existsSync(), isFalse);
    expect(calls, contains('systemctl --user disable --now $reminderTimerName'));
  });

  test('switched off and on again, it is back', () async {
    final bg = make();
    await bg.setOn(false);
    expect(await bg.setOn(true), isTrue);
    expect(File('${root.path}/units/$reminderTimerName').existsSync(), isTrue);
    expect(await repo.getSetting(BackgroundReminders.settingKey), 'on');
  });

  test('with no systemd it is not available and switching on says no', () async {
    systemd = false;
    final bg = make();
    expect(bg.available, isFalse);
    expect(await bg.setOn(true), isFalse);
    expect(calls, isEmpty);
  });

  test('the schedule is published only while the timer is installed', () async {
    final bg = make();
    await bg.publish([item(1)]);
    expect(File('${root.path}/data/reminders.tsv').existsSync(), isFalse);
    await bg.apply();
    await bg.publish([item(1)]);
    expect(File('${root.path}/data/reminders.tsv').readAsStringSync(), contains('\tT1\tb'));
  });

  test('what the helper showed can be read, and the heartbeat is kept only while installed', () async {
    final bg = make();
    await bg.beat();
    expect(File('${root.path}/data/heartbeat').existsSync(), isFalse);
    await bg.apply();
    await bg.beat();
    expect(File('${root.path}/data/heartbeat').existsSync(), isTrue);
    File('${root.path}/data/shown.txt').writeAsStringSync('a@1\t5\n');
    expect(await bg.shown(), {'a@1'});
  });
}
