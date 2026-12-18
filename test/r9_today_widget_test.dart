import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/data/database.dart';
import 'package:taskflow/data/repository.dart';
import 'package:taskflow/platform/today_widget.dart';
import 'package:taskflow/platform/widget_style.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late Repo repo;
  final now = DateTime(2026, 10, 19, 9, 30); // a Monday

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.ensureInbox();
    repo = Repo(db, clock: () => now);
  });
  tearDown(() => db.close());

  Future<List<Task>> today() => repo.watchToday('2026-10-19').first;
  Future<Map<String, Object?>> payload({WidgetStyle style = const WidgetStyle(group: false), bool use24h = true}) async => buildWidgetPayload(
        await today(),
        now: now,
        use24h: use24h,
        projects: await repo.watchProjects().first,
        subtasks: await repo.watchSubtaskCounts().first,
        style: style,
      );
  List<Map<String, Object?>> rowsOf(Map<String, Object?> p) => (p['rows'] as List).cast<Map<String, Object?>>();

  test('lists what is due today and overdue, in the order the Today screen uses, with a title and a count', () async {
    await repo.addTask(title: 'Later today', dueDate: '2026-10-19', dueTime: '17:00');
    await repo.addTask(title: 'Late one', dueDate: '2026-10-17');
    await repo.addTask(title: 'No time', dueDate: '2026-10-19', priority: 1);
    await repo.addTask(title: 'Tomorrow', dueDate: '2026-10-20');
    await repo.addTask(title: 'Undated');

    final p = await payload();
    expect(p['title'], 'Today');
    expect(p['date'], 'Mon 19 Oct');
    expect(p['total'], 3);
    final rows = rowsOf(p);
    expect(rows.map((i) => i['title']), ['Late one', 'Later today', 'No time']);
    expect(rows[0]['kind'], 'late');
    expect(rows[1]['due'], '17:00');
    expect(rows[1]['kind'], 'today');
    expect(rows[2]['due'], 'Today');
    expect(rows[2]['p'], 1);
    expect(p['more'], 0);
    expect(rows.every((i) => (i['id'] as String).isNotEmpty), isTrue, reason: 'the id is what a tap on the widget acts on');
  });

  test('an overdue task shows its date, so you can see how old it is', () async {
    await repo.addTask(title: 'Old', dueDate: '2026-10-17');
    await repo.addTask(title: 'Older, with a time', dueDate: '2026-01-21', dueTime: '17:00');
    await repo.addTask(title: 'Last year', dueDate: '2025-12-30');
    final rows = rowsOf(await payload(use24h: false));
    String due(String title) => rows.firstWhere((r) => r['title'] == title)['due'] as String;
    expect(due('Old'), 'Oct 17');
    expect(due('Older, with a time'), 'Jan 21 5:00 PM');
    expect(due('Last year'), 'Dec 30, 2025', reason: 'the year is shown when it is not this year');
    expect(rows.every((r) => r['kind'] == 'late'), isTrue);
  });

  test('a task today whose time has passed is red, one later today is green, like the Today screen', () async {
    await repo.addTask(title: 'Earlier', dueDate: '2026-10-19', dueTime: '08:00');
    await repo.addTask(title: 'Later', dueDate: '2026-10-19', dueTime: '17:00');
    await repo.addTask(title: 'All day', dueDate: '2026-10-19');
    final rows = rowsOf(await payload());
    String kind(String title) => rows.firstWhere((r) => r['title'] == title)['kind'] as String;
    expect(kind('Earlier'), 'late', reason: 'it is 09:30 in the test');
    expect(kind('Later'), 'today');
    expect(kind('All day'), 'today');
  });

  test('shows the time the way the app is set to (12 or 24 hour)', () async {
    await repo.addTask(title: 'Call', dueDate: '2026-10-19', dueTime: '17:05');
    String time(Map<String, Object?> p) => rowsOf(p).single['due'] as String;
    expect(time(await payload(use24h: true)), '17:05');
    expect(time(await payload(use24h: false)), '5:05 PM');
  });

  test('due labels for tomorrow and later in the week (the Next 7 days list)', () async {
    final tasks = [
      for (final (title, date, time) in [('A', '2026-10-20', null), ('B', '2026-10-20', '08:30'), ('C', '2026-10-23', null)])
        await repo.getTask(await repo.addTask(title: title, dueDate: date, dueTime: time)) as Task,
    ];
    final p = buildWidgetPayload(tasks, now: now, use24h: true, style: const WidgetStyle(source: WidgetSource.week, group: false));
    expect(p['title'], 'Next 7 days');
    expect(rowsOf(p).map((r) => r['due']), ['Tomorrow', 'Tomorrow 08:30', 'Oct 23']);
    expect(rowsOf(p).map((r) => r['kind']), ['soon', 'soon', 'soon']);
  });

  test('groups tasks under their project, the Inbox first, with a count on each heading', () async {
    final work = await repo.createProject(name: 'Work', color: 0xFF112233);
    await repo.addTask(title: 'Report', projectId: work, dueDate: '2026-10-19');
    await repo.addTask(title: 'Pay rent', dueDate: '2026-10-18');
    await repo.addTask(title: 'Call', dueDate: '2026-10-19');

    final rows = rowsOf(await payload(style: const WidgetStyle(group: true)));
    expect(rows.map((r) => r['t'] == 'h' ? '# ${r['name']} (${r['n']})' : r['title']), ['# Inbox (2)', 'Pay rent', 'Call', '# Work (1)', 'Report']);
    expect(rows.firstWhere((r) => r['name'] == 'Work')['color'], 0xFF112233);
  });

  test('without grouping there are no headings and each task carries its project', () async {
    final work = await repo.createProject(name: 'Work', color: 0xFF112233);
    await repo.addTask(title: 'Report', projectId: work, dueDate: '2026-10-19');
    final rows = rowsOf(await payload());
    expect(rows, hasLength(1));
    expect(rows.single['project'], 'Work');
    expect(rows.single['color'], 0xFF112233);
  });

  test('a task shows its sub-task count and whether it repeats', () async {
    final parent = await repo.addTask(title: 'Parent', dueDate: '2026-10-19', recurrence: 'every week');
    final a = await repo.addTask(title: 'One', parentId: parent);
    await repo.addTask(title: 'Two', parentId: parent);
    await repo.completeTask(a);
    final row = rowsOf(await payload()).firstWhere((r) => r['title'] == 'Parent');
    expect(row['sub'], [1, 2]);
    expect(row['rec'], isTrue);
    expect(rowsOf(await payload()).any((r) => r['title'] == 'One'), isFalse, reason: 'sub-tasks with no date are not listed on their own');
  });

  test('carries many tasks (the widget scrolls) and says how many did not fit in the data', () async {
    for (var i = 0; i < 9; i++) {
      await repo.addTask(title: 'Task $i', dueDate: '2026-10-19');
    }
    final p = buildWidgetPayload(await today(), now: now, use24h: true, rows: 5, style: const WidgetStyle(group: false));
    expect(p['total'], 9);
    expect(rowsOf(p), hasLength(5));
    expect(p['more'], 4);
    expect(rowsOf(await payload()), hasLength(9), reason: 'the normal ceiling is far above a handful');
  });

  test('is empty on a day with nothing due, and survives being written as JSON', () async {
    final p = await payload();
    expect(p['total'], 0);
    expect(p['rows'], isEmpty);
    expect(jsonDecode(jsonEncode(p)), p);
  });

  test('a task completed from the widget is gone from the next payload; a repeating one moves on', () async {
    final once = await repo.addTask(title: 'Once', dueDate: '2026-10-19');
    final weekly = await repo.addTask(title: 'Weekly', dueDate: '2026-10-19', recurrence: 'every week');
    await repo.completeTask(once);
    await repo.completeTask(weekly);
    final p = await payload();
    expect(p['total'], 0, reason: 'a repeating task goes to its next date, as in the app');
  });

  group('style', () {
    test('is sent as plain numbers, with both colour sets when it follows the phone', () {
      final auto = const WidgetStyle(palette: WidgetPalette.auto, opacity: 60, textSize: 2).toJson();
      expect(auto['auto'], isTrue);
      expect(auto['opacity'], 60);
      expect(auto['textSize'], 2);
      final light = auto['colors'] as Map, dark = auto['colorsDark'] as Map;
      expect(light['bg'], isNot(dark['bg']));
      expect(jsonDecode(jsonEncode(auto)), auto);
      final blue = const WidgetStyle(palette: WidgetPalette.blue).toJson();
      expect(blue['auto'], isFalse);
      expect((blue['colors'] as Map)['bg'], (blue['colorsDark'] as Map)['bg'], reason: 'a fixed colour is the same in light and dark');
    });

    test('is saved and read back, and bad values are brought into range', () async {
      expect((await WidgetStyle.load(repo)).opacity, 90, reason: 'the default');
      await const WidgetStyle(palette: WidgetPalette.rose, opacity: 50, textSize: 2, group: false, source: WidgetSource.inbox).save(repo);
      final back = await WidgetStyle.load(repo);
      expect((back.palette, back.opacity, back.textSize, back.group, back.source), (WidgetPalette.rose, 50, 2, false, WidgetSource.inbox));
      await repo.setSetting('widget.opacity', '5');
      await repo.setSetting('widget.textSize', '9');
      await repo.setSetting('widget.palette', 'nonsense');
      final odd = await WidgetStyle.load(repo);
      expect((odd.opacity, odd.textSize, odd.palette), (20, 2, WidgetPalette.dark));
    });

    test('the title cycles through the lists and comes back round', () {
      expect(WidgetSource.today.next, WidgetSource.week);
      expect(WidgetSource.week.next, WidgetSource.inbox);
      expect(WidgetSource.inbox.next, WidgetSource.today);
    });

    test('a change to a widget setting is announced, other settings are not', () async {
      final seen = <int>[];
      final sub = WidgetStyle.changes(repo).listen((_) => seen.add(seen.length));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final start = seen.length;
      await repo.setSetting('themeMode', 'dark');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(seen.length, start, reason: 'the app theme is not a widget setting');
      await repo.setSetting('widget.opacity', '70');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(seen.length, greaterThan(start));
      await sub.cancel();
    });
  });
}
