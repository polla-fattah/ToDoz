import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/platform/linux_background.dart';
import 'package:taskflow/platform/linux_reminders.dart';

QueuedNotification n(int id, DateTime at, {String title = 'Task', String body = 'Due'}) =>
    QueuedNotification(id: id, at: at, title: title, body: body, taskId: 't$id');

void main() {
  final t0 = DateTime.fromMillisecondsSinceEpoch(1797645932000); // a fixed moment

  group('the schedule file', () {
    test('one line per reminder: key, epoch seconds, title, body', () {
      expect(renderSchedule([n(7, t0, title: 'Buy milk', body: '30 min before')]), '7@1797645932000\t1797645932\tBuy milk\t30 min before\n');
    });

    test('tabs and newlines in a title or body become spaces, so a line stays one line', () {
      final line = renderSchedule([n(1, t0, title: 'a\tb\nc', body: 'x\r\ny\tz')]);
      expect(line.split('\n').where((l) => l.isNotEmpty).length, 1);
      expect(line, contains('\ta b c\t'));
      expect(line, contains('\tx  y z\n'));
    });

    test('an empty title is given a name, so the fields keep their places', () {
      expect(renderSchedule([n(1, t0, title: '')]), contains('\tReminder\t'));
    });

    test('the daily digest is written like any other reminder', () {
      final d = QueuedNotification(id: -1, at: t0, title: 'Your day in ToDoz', body: 'Nothing is due today.', digest: true);
      expect(renderSchedule([d]), '-1@1797645932000\t1797645932\tYour day in ToDoz\tNothing is due today.\n');
    });
  });

  group('the record of shown reminders', () {
    test('keys are read from before the tab, blank lines ignored', () {
      expect(parseShown('x@1\t100\n\ny@2\t200\n'), {'x@1', 'y@2'});
      expect(parseShown('x@1\n'), {'x@1'});
    });
  });

  group('the systemd units', () {
    test('the service runs the script once with the data folder', () {
      final u = serviceUnit('/home/me/.local/share/dev.polla.todoz/notify-due.sh', '/home/me/.local/share/dev.polla.todoz');
      expect(u, contains('Type=oneshot'));
      expect(u, contains('ExecStart=/bin/sh "/home/me/.local/share/dev.polla.todoz/notify-due.sh" "/home/me/.local/share/dev.polla.todoz"'));
    });

    test('the timer fires every minute, accurately, and is wanted at login', () {
      expect(timerUnit, contains('OnCalendar=minutely'));
      expect(timerUnit, contains('AccuracySec=1s'));
      expect(timerUnit, contains('WantedBy=timers.target'));
    });
  });

  // The real script, run with sh and a fake notify-send. Only where there is a Linux shell.
  group('the script', skip: !Platform.isLinux ? 'needs a Linux shell' : null, () {
    late Directory root;
    late Directory data;
    late Directory bin;
    late File out;
    late File script;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    String line(String key, int at, String title, [String body = 'Due']) => '$key\t$at\t$title\t$body\n';

    Future<void> run({String? app}) async {
      script.writeAsStringSync(notifyDueScript(app ?? Platform.resolvedExecutable));
      final r = await Process.run('sh', [script.path, data.path], environment: {
        'PATH': '${bin.path}:/usr/bin:/bin',
        'XDG_CONFIG_HOME': '${root.path}/config',
        'HOME': root.path,
      });
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    }

    List<String> shown() => out.existsSync() ? out.readAsLinesSync() : [];

    setUp(() {
      root = Directory.systemTemp.createTempSync('todoz_bg');
      data = Directory('${root.path}/data')..createSync();
      bin = Directory('${root.path}/bin')..createSync();
      out = File('${root.path}/out.txt');
      script = File('${data.path}/notify-due.sh');
      final fake = File('${bin.path}/notify-send')..writeAsStringSync('#!/bin/sh\nprintf "TITLE=%s BODY=%s\\n" "\$6" "\$7" >> "${out.path}"\n');
      Process.runSync('chmod', ['+x', fake.path]);
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('a due reminder is shown once, even if the script runs again', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, 'Buy milk', '30 min before'));
      await run();
      await run();
      expect(shown(), ['TITLE=Buy milk BODY=30 min before']);
    });

    test('a reminder that is not due yet is left alone', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now + 600, 'Later'));
      await run();
      expect(shown(), isEmpty);
    });

    test('a reminder more than two minutes late is not shown', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 300, 'Missed'));
      await run();
      expect(shown(), isEmpty);
    });

    test('while the app is running (fresh heartbeat) nothing is shown', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, 'Buy milk'));
      File('${data.path}/heartbeat').writeAsStringSync('');
      await run();
      expect(shown(), isEmpty);
    });

    test('an old heartbeat (the app was closed) does not stop it', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, 'Buy milk'));
      final hb = File('${data.path}/heartbeat')..writeAsStringSync('');
      hb.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
      await run();
      expect(shown(), ['TITLE=Buy milk BODY=Due']);
    });

    test('one the app already marked as shown is not shown again', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, 'Buy milk'));
      File('${data.path}/shown.txt').writeAsStringSync('a@1\t$now\n');
      await run();
      expect(shown(), isEmpty);
    });

    test('shell characters in a title are shown as text and never run', () async {
      final marker = File('${root.path}/pwned');
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, '\$(touch ${marker.path}) `touch ${marker.path}` "q" \'s\'', '\$HOME'));
      await run();
      expect(marker.existsSync(), isFalse);
      expect(shown().single, contains('TITLE=\$(touch ${marker.path}) `touch ${marker.path}` "q" \'s\' BODY=\$HOME'));
    });

    test('without notify-send it falls back to gdbus, with titles that start with a dash intact', () async {
      // A PATH with only the basic tools and a fake gdbus, so a real notify-send on this machine is not found.
      final tools = Directory('${root.path}/tools')..createSync();
      for (final t in ['date', 'stat', 'cut', 'grep', 'awk', 'mv', 'rm', 'rmdir', 'cat']) {
        final real = ['/usr/bin/$t', '/bin/$t'].firstWhere((f) => File(f).existsSync());
        Link('${tools.path}/$t').createSync(real);
      }
      File('${bin.path}/notify-send').deleteSync();
      final fake = File('${bin.path}/gdbus')..writeAsStringSync('#!/bin/sh\nprintf "TITLE=%s BODY=%s\\n" "\${13}" "\${14}" >> "${out.path}"\n');
      Process.runSync('chmod', ['+x', fake.path]);
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, '-dash title', 'Due'));
      script.writeAsStringSync(notifyDueScript(Platform.resolvedExecutable));
      final r = await Process.run('/bin/sh', [script.path, data.path],
          environment: {'PATH': '${tools.path}:${bin.path}', 'XDG_CONFIG_HOME': '${root.path}/config', 'HOME': root.path});
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(shown(), ['TITLE=-dash title BODY=Due']);
    });

    test('old records in shown.txt are dropped after a day', () async {
      File('${data.path}/shown.txt').writeAsStringSync('old@1\t${now - 100000}\nnew@2\t${now - 10}\n');
      File('${data.path}/reminders.tsv').writeAsStringSync('');
      await run();
      expect(File('${data.path}/shown.txt').readAsStringSync(), 'new@2\t${now - 10}\n');
    });

    test('when the app has been removed, the helper deletes its own files', () async {
      File('${data.path}/reminders.tsv').writeAsStringSync(line('a@1', now - 10, 'Buy milk'));
      final units = Directory('${root.path}/config/systemd/user')..createSync(recursive: true);
      File('${units.path}/todoz-reminders.timer').writeAsStringSync('x');
      File('${units.path}/todoz-reminders.service').writeAsStringSync('x');
      await run(app: '${root.path}/no-such-app');
      expect(shown(), isEmpty);
      expect(data.existsSync() ? data.listSync() : [], isEmpty);
      expect(units.listSync(), isEmpty);
    });
  });
}
