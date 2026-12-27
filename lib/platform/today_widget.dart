import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:home_widget/home_widget.dart';
import 'package:taskflow_core/backup.dart' show inboxId;
import 'package:taskflow_core/date_parser.dart';

import '../data/database.dart';
import '../data/repository.dart';
import '../sync/background_sync.dart';
import '../sync/secure_token_store.dart';
import 'geofence_service.dart';
import 'notification_service.dart';
import 'widget_style.dart';

const _widgetProvider = 'com.taskflow.taskflow.TodayWidgetProvider';
const _dataKey = 'today_json';

/// How many tasks the widget carries. It scrolls, so this is a ceiling, not what fits on screen.
const widgetRows = 40;

const _months = ['', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// When a task is due, as the widget writes it, and how urgent that is: `late`, `today`, `soon` or `none`.
/// A date before today is shown as the date itself ("Nov 15"), not just "Overdue", so you can see how old it is.
({String? text, String kind}) widgetDueLabel(Task t, {required DateTime now, required bool use24h}) {
  final due = t.dueDate;
  if (due == null) return (text: null, kind: 'none');
  final today = formatDate(dateOnly(now));
  final tomorrow = formatDate(dateOnly(now).add(const Duration(days: 1)));
  final m = t.dueTime == null ? null : parseClock(t.dueTime!);
  final time = m == null ? null : formatTime(m, use24h: use24h);
  final date = parseIsoDate(due);
  String day() {
    if (date == null) return due;
    return date.year == now.year ? '${_months[date.month]} ${date.day}' : '${_months[date.month]} ${date.day}, ${date.year}';
  }

  if (due.compareTo(today) < 0) return (text: time == null ? day() : '${day()} $time', kind: 'late');
  // Today, but the time has gone by: the Today screen lists it as overdue, so the widget shows it in red too.
  if (due == today) return (text: time ?? 'Today', kind: m != null && dueMoment(due, t.dueTime).isBefore(now) ? 'late' : 'today');
  if (due == tomorrow) return (text: time == null ? 'Tomorrow' : 'Tomorrow $time', kind: 'soon');
  return (text: time == null ? day() : '${day()} $time', kind: 'soon');
}

/// What the Android home-screen widget shows, as a small JSON-able map: its title, the look, and a flat list of
/// rows, each a project heading (`h`) or a task (`task`). Pure, so it can be tested without a phone.
Map<String, Object?> buildWidgetPayload(
  List<Task> tasks, {
  required DateTime now,
  required bool use24h,
  List<Project> projects = const [],
  Map<String, (int, int)> subtasks = const {},
  WidgetStyle style = const WidgetStyle(),
  int rows = widgetRows,
}) {
  const weekdays = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final byId = {for (final p in projects) p.id: p};
  final order = [
    for (final p in projects)
      if (p.id == inboxId) p.id,
    for (final p in projects)
      if (p.id != inboxId) p.id,
  ];
  final shown = tasks.take(rows).toList();

  Map<String, Object?> row(Task t) {
    final project = byId[t.projectId];
    final due = widgetDueLabel(t, now: now, use24h: use24h);
    final sub = subtasks[t.id];
    return {
      't': 'task',
      'id': t.id,
      'title': t.title,
      'due': due.text,
      'kind': due.kind,
      'p': t.priority,
      'project': project?.name,
      'color': project?.color,
      'sub': sub == null || sub.$2 == 0 ? null : [sub.$1, sub.$2],
      'rec': t.recurrence != null,
    };
  }

  final out = <Map<String, Object?>>[];
  if (style.group) {
    final groups = <String, List<Task>>{};
    for (final t in shown) {
      groups.putIfAbsent(t.projectId, () => []).add(t);
    }
    final keys = [...order.where(groups.containsKey), ...groups.keys.where((k) => !order.contains(k))];
    for (final k in keys) {
      final project = byId[k];
      out.add({'t': 'h', 'name': project?.name ?? 'Project', 'color': project?.color, 'n': groups[k]!.length});
      out.addAll(groups[k]!.map(row));
    }
  } else {
    out.addAll(shown.map(row));
  }

  return {
    'date': '${weekdays[now.weekday]} ${now.day} ${_months[now.month]}',
    'title': style.source.title,
    'total': tasks.length,
    'more': tasks.length > rows ? tasks.length - rows : 0,
    'style': style.toJson(),
    'rows': out,
  };
}

/// Keeps the Android home-screen widget showing today's tasks. The native widget only draws what is
/// written here; tapping a task opens it, and tapping its circle completes it (see [widgetBackgroundCallback]).
class TodayWidget with WidgetsBindingObserver {
  TodayWidget(this.repo);

  final Repo repo;
  StreamSubscription<List<Task>>? _sub;
  StreamSubscription<void>? _styleSub;
  String? _subscribedFor;
  Timer? _later;

  static bool get supported => !kIsWeb && Platform.isAndroid;

  /// Starts following the data (in the app).
  void start() {
    if (!supported) return;
    WidgetsBinding.instance.addObserver(this);
    _follow();
    // A change in the widget's look (colour, transparency, what it lists) redraws it at once.
    _styleSub = WidgetStyle.changes(repo).listen((_) {
      _later?.cancel();
      _later = Timer(const Duration(milliseconds: 300), () => unawaited(push()));
    });
  }

  /// Re-subscribes when the day has changed, so the widget never lags a day behind.
  void _follow() {
    final today = formatDate(dateOnly(repo.now));
    if (_subscribedFor == today) return;
    _subscribedFor = today;
    _sub?.cancel();
    _sub = repo.watchToday(today).listen((_) {
      _later?.cancel();
      _later = Timer(const Duration(milliseconds: 700), () => unawaited(push()));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed || state == AppLifecycleState.paused) {
      _follow();
      unawaited(push());
    }
  }

  /// Writes today's tasks for the widget and asks Android to redraw it. Safe to call from a background isolate.
  Future<void> push() async {
    if (!supported) return;
    try {
      final now = repo.now;
      final style = await WidgetStyle.load(repo);
      final tasks = await _tasksFor(style.source, now);
      final use24h = (await repo.getSetting('use24h')) != 'false';
      final projects = await repo.watchProjects().first;
      final subtasks = await repo.watchSubtaskCounts().first;
      final payload = buildWidgetPayload(tasks, now: now, use24h: use24h, projects: projects, subtasks: subtasks, style: style);
      await HomeWidget.saveWidgetData<String>(_dataKey, jsonEncode(payload));
      await HomeWidget.updateWidget(qualifiedAndroidName: _widgetProvider);
    } catch (_) {
      // No widget on the home screen, or the plugin is not there: nothing to update.
    }
  }

  Future<List<Task>> _tasksFor(WidgetSource source, DateTime now) async {
    final today = formatDate(dateOnly(now));
    switch (source) {
      case WidgetSource.today:
        return repo.watchToday(today).first;
      case WidgetSource.week:
        final last = formatDate(dateOnly(now).add(const Duration(days: 7)));
        return [for (final t in await repo.watchScheduled().first) if (t.dueDate!.compareTo(last) <= 0) t];
      case WidgetSource.inbox:
        return repo.watchProjectTasks(inboxId).first;
    }
  }

  void dispose() {
    _later?.cancel();
    _styleSub?.cancel();
    _sub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}

/// The widget's title was tapped: show the next list (Today, Next 7 days, Inbox) from what the phone has, then
/// [sync] and draw it again with what arrived.
Future<void> switchWidgetSource(Repo repo, {required Future<void> Function() redraw, required Future<void> Function() sync}) async {
  final style = await WidgetStyle.load(repo);
  await style.copyWith(source: style.source.next).save(repo);
  await redraw();
  try {
    await sync();
  } catch (_) {
    // Offline: the list stays as it is until the next sync.
  }
  await redraw();
}

/// Carries out `taskflow://complete?id=...` or `taskflow://snooze?id=...&until=milliseconds`.
Future<void> applyTaskLink(Repo repo, Uri uri) async {
  final id = uri.queryParameters['id'];
  if (id == null || id.isEmpty) return;
  if (uri.host == 'complete') {
    await repo.completeTask(id);
  } else if (uri.host == 'snooze') {
    final until = int.tryParse(uri.queryParameters['until'] ?? '');
    await repo.snoozeTask(id, until == null ? repo.now.add(const Duration(minutes: 10)) : DateTime.fromMillisecondsSinceEpoch(until));
  }
}

/// Runs in a background isolate when a task's circle is tapped in the widget (taskflow://complete?id=...), or when Done
/// or Snooze is pressed on a ringing alarm (the latter as `taskflow://snooze?id=...&until=milliseconds`).
/// Opens its own database connection, completes the task with the same rules as the app, syncs, then redraws
/// the widget and rebuilds the reminders (a completed task must not remind).
@pragma('vm:entry-point')
Future<void> widgetBackgroundCallback(Uri? uri) async {
  if (uri == null) return;
  if (uri.host == 'source') {
    final db = AppDatabase(driftDatabase(name: 'taskflow'));
    try {
      final repo = Repo(db);
      final notifications = NotificationService(repo);
      await switchWidgetSource(
        repo,
        redraw: TodayWidget(repo).push,
        sync: () async {
          await notifications.init();
          await runBackgroundSync(repo: repo, tokens: SecureTokenStore(), alerts: notifications, reminders: notifications);
        },
      );
    } finally {
      await db.close();
    }
    return;
  }
  if (uri.host != 'complete' && uri.host != 'snooze') return;
  final id = uri.queryParameters['id'];
  if (id == null || id.isEmpty) return;
  final db = AppDatabase(driftDatabase(name: 'taskflow'));
  try {
    final repo = Repo(db);
    try {
      await applyTaskLink(repo, uri);
    } on RuleException {
      // For example a read-only member's task: leave it, the widget redraws below.
    }
    try {
      // Send the completion now (and bring in what others changed) instead of waiting for the next turn of the job.
      await runBackgroundSync(repo: repo, tokens: SecureTokenStore());
    } catch (_) {
      // Offline: it goes with the next sync.
    }
    await TodayWidget(repo).push();
    final notifications = NotificationService(repo);
    await notifications.init();
    await notifications.sync();
    await syncGeofencesQuietly(repo); // a completed task must not remind at its place either
  } finally {
    await db.close();
  }
}
