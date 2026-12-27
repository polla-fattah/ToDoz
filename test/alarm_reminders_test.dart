import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:taskflow/app.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/platform/today_widget.dart' show applyTaskLink;
import 'package:taskflow/sync/sync_engine.dart';
import 'package:taskflow/ui/catalog.dart';
import 'package:taskflow/ui/notification_controls.dart';
import 'package:taskflow/ui/quick_add_sheet.dart';
import 'package:taskflow_core/backup.dart' show inboxId;
import 'package:taskflow_core/location.dart';
import 'package:taskflow_core/reminder.dart';
import 'package:taskflow_core/sync.dart';
import 'package:taskflow_server/api.dart';
import 'package:taskflow_server/store.dart';

/// Calls the real server code in the same process. With [old] it behaves like a server from before alarm reminders:
/// it says nothing about its version, and refuses a whole message that names a field it does not know.
class _Transport implements SyncTransport {
  _Transport(this.handler, this.token);
  final Handler handler;
  final String token;
  bool old = false;

  @override
  Future<SyncResponse> sync(SyncRequest request) async {
    if (old && request.changes.any((c) => !knowsColumn(1, c.table, c.col))) throw SyncTransportException('status 400');
    final body = request.toJson();
    if (old) body.remove('schema');
    final response = await handler(Request('POST', Uri.parse('http://localhost/v1/sync'),
        headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'}, body: jsonEncode(body)));
    if (response.statusCode != 200) throw SyncTransportException('status ${response.statusCode}');
    final json = jsonDecode(await response.readAsString()) as Map<String, Object?>;
    if (old) json.remove('schema');
    return SyncResponse.fromJson(json);
  }
}

/// A phone whose permissions the test decides.
class _Phone extends NotificationControls {
  _Phone(this.ready);
  AlarmReadiness ready;
  final asked = <String>[];

  @override
  bool get supported => true;
  @override
  Future<bool> requestPermissions() async {
    asked.add('permissions');
    ready = AlarmReadiness(fullScreen: ready.fullScreen, audible: ready.audible);
    return true;
  }

  @override
  Future<({bool notifications, bool exact})> permissionStatus() async => (notifications: ready.notifications, exact: ready.exact);
  @override
  Future<AlarmReadiness?> alarmReadiness() async => ready;
  @override
  Future<void> openFullScreenSettings() async => asked.add('full screen');
  @override
  Future<void> testAlarm({bool speak = false}) async => asked.add('test');
}

const _ring = TaskAlert(mode: AlertMode.alarm, speakTitle: true);

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Reminders that ring like an alarm clock ("Alarm" on a task).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final now = DateTime(2026, 10, 19, 9);

  group('on the phone', () {
    late AppDatabase db;
    late Repo repo;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = Repo(db, clock: () => now);
      await db.ensureInbox();
    });
    tearDown(() => db.close());

    test('a new task only notifies; an alarm is kept, and rings at a time and at a place', () async {
      final plain = await repo.addTask(title: 'Plain', dueDate: '2026-10-19', dueTime: '12:00');
      expect((await repo.getTask(plain))!.alert.rings, isFalse);

      final id = await repo.addTask(title: 'Buy medicine', dueDate: '2026-10-19', dueTime: '10:00', reminders: [ReminderSpec.before(15)]);
      await repo.setAlert(id, _ring);
      final place = await repo.createPlace(name: 'Ramada', latitude: 36.1918633, longitude: 43.9553303, radiusMeters: 250);
      await repo.addLocationReminder(id, place, LocationTrigger.arrive);

      final fires = upcomingFires(await repo.reminderTasks(), now, autoLeadMinutes: 30, limit: 10);
      expect([for (final f in fires) (f.taskId == id, f.at.hour * 60 + f.at.minute, f.alert.rings, f.alert.speakTitle)],
          [(true, 570, true, true), (true, 585, true, true), (false, 690, false, false)], reason: 'the automatic reminder rings too');
      final watched = (await repo.watchedPlaces()).single.toJson();
      expect((watched['tasks'] as List).single, containsPair('alarm', true));
      expect((watched['tasks'] as List).single, containsPair('speak', true));
    });

    test('a map link in Quick Add becomes a place and an arrival reminder, once per place', () async {
      const link = 'https://www.google.com/maps/place/Ramada/@36.1918633,43.9553303,17z';
      for (final t in ['Pick up the cake', 'Pay the deposit']) {
        await repo.addFromPlan(await repo.planQuickAdd('$t $link p1'), fields: const TaskFields(alert: _ring));
      }
      expect((await repo.watchPlaces().first).map((p) => (p.name, p.latitude, p.longitude)), [('Ramada', 36.1918633, 43.9553303)]);
      final tasks = (await repo.watchedPlaces()).single.tasks;
      expect({for (final t in tasks) t.title}, {'Pick up the cake', 'Pay the deposit'});
      expect(tasks.every((t) => t.trigger == LocationTrigger.arrive && t.alert.rings), isTrue);
    });

    test('Done and Snooze on the alarm screen reach the task', () async {
      final id = await repo.addTask(title: 'Buy medicine', dueDate: '2026-10-19', dueTime: '10:00');
      await repo.setAlert(id, _ring);
      final until = now.add(const Duration(minutes: 10));
      await applyTaskLink(repo, Uri.parse('taskflow://snooze?id=$id&until=${until.millisecondsSinceEpoch}'));
      final fire = upcomingFires(await repo.reminderTasks(), now, autoLeadMinutes: null, limit: 10).first;
      expect((fire.at, fire.alert.rings), (until, true));
      await applyTaskLink(repo, Uri.parse('taskflow://complete?id=$id'));
      expect(upcomingFires(await repo.reminderTasks(), now, autoLeadMinutes: 30, limit: 10), isEmpty);
    });
  });

  group('sync', () {
    late Store server;
    late Handler api;
    late Account owner;
    setUp(() {
      server = Store.open(':memory:');
      api = buildApi(server, config: const ApiConfig(trustProxy: true, syncPerMinute: 100000));
      owner = server.createUser('Owner');
    });
    tearDown(() => server.close());

    Future<(Repo, SyncEngine, _Transport)> device(String name) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.ensureSyncMeta();
      await db.ensureInbox();
      final transport = _Transport(api, server.redeemInvite(server.createInvite(owner.id), name)!.token);
      final engine = SyncEngine(db, transport);
      await engine.enable();
      return (Repo(db, clock: () => now), engine, transport);
    }

    test('an alarm reaches the other phone', () async {
      final (a, ea, _) = await device('a');
      final (b, eb, _) = await device('b');
      final id = await a.addTask(title: 'Buy medicine');
      await a.setAlert(id, _ring);
      await ea.run();
      await eb.run();
      final t = (await b.getTask(id))!;
      expect((t.alert.rings, t.alert.speakTitle), (true, true));
    });

    test('with a server that does not know alarms yet everything else syncs, and the alarm follows after its update', () async {
      final (a, ea, ta) = await device('a');
      final (b, eb, _) = await device('b');
      ta.old = true;
      final id = await a.addTask(title: 'Buy medicine');
      await a.setAlert(id, _ring);
      await ea.run();
      expect(await ea.pending(), 0, reason: 'what waits for the server is not shown as unsent');
      await eb.run();
      expect((await b.getTask(id))!.title, 'Buy medicine');
      expect((await b.getTask(id))!.alert.rings, isFalse);

      ta.old = false;
      await ea.run();
      await eb.run();
      expect((await b.getTask(id))!.alert.rings, isTrue);
    });
  });

  group('screens', () {
    late AppDatabase db;
    late Repo repo;
    late Catalog catalog;
    late String task;

    Future<void> start(WidgetTester tester, _Phone? phone) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 1000);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        db = AppDatabase(NativeDatabase.memory());
        repo = Repo(db, clock: () => now);
        await db.ensureInbox();
        task = await repo.addTask(title: 'Talk to Sam', dueDate: '2026-10-19');
      });
      catalog = Catalog(repo)..notifications = phone;
      await tester.pumpWidget(TaskFlowApp(catalog: catalog));
      await settle(tester);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      catalog.dispose();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('choosing Alarm on a task saves it and asks for what is missing', (tester) async {
      final phone = _Phone(const AlarmReadiness(notifications: false, exact: false, fullScreen: false));
      await start(tester, phone);
      await tester.tap(find.text('Talk to Sam'));
      await settle(tester);
      await tester.scrollUntilVisible(find.byKey(const Key('alert-alarm')), 200, scrollable: find.byType(Scrollable).last);
      expect(find.byKey(const Key('alert-speak')), findsNothing);
      await tester.tap(find.byKey(const Key('alert-alarm')));
      await settle(tester);
      expect(phone.asked, ['permissions']);
      expect(find.textContaining('over the lock screen?'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await settle(tester);
      expect(phone.asked, ['permissions', 'full screen']);

      await tester.tap(find.byKey(const Key('alert-speak')));
      await settle(tester);
      final saved = (await tester.runAsync(() => repo.getTask(task)))!.alert;
      expect((saved.rings, saved.speakTitle), (true, true));

      await tester.tap(find.byKey(const Key('alert-notification')));
      await settle(tester);
      expect((await tester.runAsync(() => repo.getTask(task)))!.alert.rings, isFalse);
      await finish(tester);
    });

    testWidgets('Quick Add has an Alarm switch and shows the place of a map link', (tester) async {
      await start(tester, null);
      await tester.tap(find.byType(FloatingActionButton).first);
      await settle(tester);
      expect(find.byType(QuickAddSheet), findsOneWidget);
      await tester.enterText(find.descendant(of: find.byType(QuickAddSheet), matching: find.byType(TextField)), 'Get cake https://www.google.com/maps/place/Ramada/@36.1918633,43.9553303,17z');
      await tester.pump();
      expect(find.text('Arrive at Ramada'), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick-alarm')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add task'));
      await settle(tester);
      final all = (await tester.runAsync(() => repo.watchProjectTasks(inboxId).first))!;
      expect(all.singleWhere((t) => t.title == 'Get cake').alert.rings, isTrue);
      await finish(tester);
    });

    testWidgets('Settings says what keeps alarms from ringing, and can ring one as a test', (tester) async {
      final phone = _Phone(const AlarmReadiness(audible: false));
      await start(tester, phone);
      await tester.tap(find.text('Settings'));
      await settle(tester);
      await tester.scrollUntilVisible(find.byKey(const Key('test-alarm')), 300, scrollable: find.byType(Scrollable).last);
      expect(find.textContaining('alarm volume of this phone is at zero'), findsOneWidget);
      await tester.tap(find.byKey(const Key('test-alarm')));
      await tester.pump();
      expect(phone.asked, ['test']);
      await finish(tester);
    });
  });
}
