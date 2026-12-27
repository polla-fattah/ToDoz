import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:taskflow_core/backup.dart' show inboxId;
import 'package:taskflow_core/date_parser.dart';
import 'package:taskflow_core/location.dart' show LocationTrigger;
import 'package:taskflow_core/reminder.dart';

import '../data/database.dart';
import '../data/repository.dart';
import 'alert_controls.dart';
import 'catalog.dart';
import 'common.dart';
import 'location_dialogs.dart';
import 'when_dialogs.dart';

/// What one line of the task page says: the main words, then smaller ones under them. Empty when nothing is set.
/// The web app has the same lines (server/web/src/lib/lines.ts): keep the words alike.
class LineText {
  const LineText({this.date = '', this.main = '', this.more = const []});

  /// The part that carries the colour of the date.
  final String date;
  final String main;
  final List<String> more;

  bool get isEmpty => date.isEmpty && main.isEmpty;
}

LineText whenText(Task task, DateTime now, {required bool use24h}) {
  final takes = task.durationMinutes;
  final more = <String>[
    if (task.dueDate != null && task.recurrence != null) 'Repeats ${task.recurrence}',
    if (task.deadline != null) 'Deadline ${dueLabel(task.deadline!, now)}',
  ];
  if (task.dueDate != null) {
    final minutes = task.dueTime == null ? null : parseClock(task.dueTime!);
    final time = minutes == null ? '' : ', ${formatTime(minutes, use24h: use24h)}';
    return LineText(date: '${dueLabel(task.dueDate!, now)}$time', main: takes == null ? '' : ' for ${formatDuration(takes)}', more: more);
  }
  if (takes != null) more.insert(0, 'Takes ${formatDuration(takes)}');
  return more.isEmpty ? const LineText() : LineText(main: more.first, more: more.sublist(1));
}

String placeReminderText(LocationReminder r, List<Place> places) {
  final name = places.where((p) => p.id == r.placeId).firstOrNull?.name ?? 'an unknown place';
  return LocationTrigger.decode(r.kind) == LocationTrigger.leave ? 'When I leave $name' : 'When I arrive at $name';
}

/// The reminder that comes by itself when a task has a time and none of its own.
String? automaticReminderText(Task task, List<Reminder> reminders, int? autoMinutes) =>
    reminders.isEmpty && task.dueTime != null && autoMinutes != null ? '${ReminderSpec.before(autoMinutes).describe()} (automatic)' : null;

LineText remindText(Task task, List<Reminder> reminders, List<LocationReminder> atPlaces, List<Place> places, {required bool use24h, int? autoMinutes}) {
  final automatic = automaticReminderText(task, reminders, autoMinutes);
  final all = <String>[
    ?automatic,
    for (final r in reminders) ReminderSpec.decode(r.spec)?.describe(use24h: use24h) ?? r.spec,
    for (final r in atPlaces) placeReminderText(r, places),
    if (task.alert.rings) task.alert.speakTitle ? 'Rings as an alarm, read aloud' : 'Rings as an alarm',
  ];
  return all.isEmpty ? const LineText() : LineText(main: all.first, more: all.sublist(1));
}

/// The lines of a task: one per question, always in the same place. Each says what is set, and tapping it opens the
/// one place where that is changed.
class TaskLines extends StatelessWidget {
  const TaskLines({super.key, required this.task, required this.onLabels});
  final Task task;
  final VoidCallback onLabels;

  @override
  Widget build(BuildContext context) {
    final catalog = AppScope.of(context);
    final repo = catalog.repo;
    final cs = Theme.of(context).colorScheme;
    final now = repo.now;
    final section = catalog.section(task.sectionId);
    final overdue = isOverdue(dueDate: task.dueDate, dueTime: task.dueTime, now: now);
    final dateColor = overdue ? cs.error : (task.dueDate == formatDate(now) ? const Color(0xFF058527) : null);

    return Column(children: [
      _Line(
        key: const Key('line-when'),
        icon: Icons.event_outlined,
        text: whenText(task, now, use24h: catalog.use24h),
        dateColor: dateColor,
        empty: 'Add a date',
        onTap: (line) => _openEditor(line, 'When', _WhenEditor(taskId: task.id)),
      ),
      _Reminders(
        taskId: task.id,
        builder: (context, reminders, atPlaces) => _Line(
          key: const Key('line-remind'),
          icon: Icons.notifications_none,
          text: remindText(task, reminders, atPlaces, catalog.places, use24h: catalog.use24h, autoMinutes: catalog.autoReminderMinutes),
          empty: 'Add a reminder',
          onTap: (line) => _openEditor(line, 'Remind me', _RemindEditor(taskId: task.id)),
        ),
      ),
      _Line(
        key: const Key('line-priority'),
        icon: task.priority == 4 ? Icons.flag_outlined : Icons.flag,
        iconColor: priorityColor(task.priority, cs),
        text: LineText(main: 'Priority ${task.priority}'),
        onTap: (_) async {
          final p = await pickFromList<int>(context, 'Priority', [for (final p in [1, 2, 3, 4]) (p, 'Priority $p')], selected: task.priority);
          if (p != null && context.mounted) await guarded(context, () => repo.updateTask(task.id, priority: p));
        },
      ),
      _Line(
        key: const Key('line-project'),
        icon: Icons.folder_outlined,
        text: LineText(main: [catalog.project(task.projectId)?.name ?? '', ?section?.name].join(', ')),
        onTap: task.parentId != null ? null : (_) => _move(context, catalog), // a sub-task goes where its parent goes
      ),
      _Line(
        key: const Key('line-labels'),
        icon: Icons.sell_outlined,
        text: LineText(main: [for (final l in catalog.labelsFor(task.id)) l.name].join(', ')),
        empty: 'Add labels',
        onTap: (_) => onLabels(),
      ),
      if (catalog.isShared(task.projectId))
        _Line(
          key: const Key('line-assignee'),
          icon: Icons.person_outline,
          text: task.assigneeId == null
              ? const LineText()
              : LineText(
                  main: 'Assigned to ${catalog.displayName(task.assigneeId)}',
                  more: [if (task.assignedBy != null && task.assignedBy != task.assigneeId) 'by ${catalog.displayName(task.assignedBy)}'],
                ),
          empty: 'Assign to someone',
          onTap: !catalog.canEdit(task.projectId) ? null : (_) => _assign(context, catalog),
        ),
    ]);
  }

  /// Moves the task to a project, or to a section of the project it is in.
  Future<void> _move(BuildContext context, Catalog catalog) async {
    final sections = catalog.sectionsOf(task.projectId);
    final items = <((String, String?), String)>[
      for (final (id, name) in [(inboxId, 'Inbox'), for (final (p, depth) in catalog.projectTree()) (p.id, '${'    ' * depth}${p.name}')]) ...[
        ((id, null), name),
        if (id == task.projectId)
          for (final s in sections) ((id, s.id), '        ${s.name}'),
      ],
    ];
    final picked = await pickFromList<(String, String?)>(context, 'Move to', items, selected: (task.projectId, task.sectionId));
    if (picked == null || picked == (task.projectId, task.sectionId) || !context.mounted) return;
    await guarded(context, () => catalog.repo.moveTask(task.id, projectId: picked.$1, sectionId: picked.$2));
  }

  Future<void> _assign(BuildContext context, Catalog catalog) async {
    final picked = await pickFromList<String>(
      context,
      'Assign to',
      [('', 'Nobody'), for (final m in catalog.sharedOf(task.projectId)!.members) (m.userId, m.userId == catalog.me ? '${m.name} (you)' : m.name)],
      selected: task.assigneeId ?? '',
    );
    if (picked != null && context.mounted) await guarded(context, () => catalog.repo.assignTask(task.id, picked.isEmpty ? null : picked));
  }
}

class _Reminders extends StatelessWidget {
  const _Reminders({required this.taskId, required this.builder});
  final String taskId;
  final Widget Function(BuildContext context, List<Reminder> reminders, List<LocationReminder> atPlaces) builder;

  @override
  Widget build(BuildContext context) {
    final repo = AppScope.repoOf(context);
    return Live<List<Reminder>>(
      id: taskId,
      create: () => repo.watchReminders(taskId),
      builder: (context, reminders) => Live<List<LocationReminder>>(
        id: taskId,
        create: () => repo.watchLocationReminders(taskId),
        builder: (context, atPlaces) => builder(context, reminders ?? const [], atPlaces ?? const []),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({super.key, required this.icon, required this.text, this.iconColor, this.dateColor, this.empty = '', this.onTap});
  final IconData icon;
  final Color? iconColor;
  final Color? dateColor;
  final LineText text;
  final String empty;

  /// Gets the line's own context, so an editor can open beside it. Null: the line only tells.
  final void Function(BuildContext line)? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final main = theme.textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w500);
    return InkWell(
      onTap: onTap == null ? null : () => onTap!(context),
      child: Container(
        constraints: const BoxConstraints(minHeight: 50),
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)))),
        child: Row(children: [
          SizedBox(width: 36, child: Align(alignment: Alignment.centerLeft, child: Icon(icon, size: 21, color: iconColor ?? cs.onSurfaceVariant))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (text.isEmpty)
                Text(empty, style: theme.textTheme.bodyLarge?.copyWith(color: cs.onSurfaceVariant))
              else if (text.date.isEmpty)
                Text(text.main, style: main)
              else
                Text.rich(TextSpan(children: [TextSpan(text: text.date, style: TextStyle(color: dateColor)), TextSpan(text: text.main)]), style: main),
              for (final m in text.more)
                Padding(padding: const EdgeInsets.only(top: 1), child: Text(m, style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant))),
            ]),
          ),
          if (onTap != null) Icon(Icons.chevron_right, size: 20, color: cs.outline),
        ]),
      ),
    );
  }
}

const double _editorWidth = 360;

/// Opens an editor beside the line it belongs to when there is room to its left (the task pane on a computer), and as
/// a sheet at the bottom otherwise.
Future<void> _openEditor(BuildContext line, String title, Widget editor) {
  final box = line.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(Offset.zero);
  final content = _Editor(title: title, child: editor);
  if (at.dx < _editorWidth + 40) {
    return showModalBottomSheet<void>(context: line, isScrollControlled: true, useRootNavigator: true, useSafeArea: true, builder: (_) => content);
  }
  return showDialog<void>(
    context: line,
    barrierColor: Colors.transparent, // the pane has dimmed the app already
    builder: (_) => CustomSingleChildLayout(
      delegate: _Beside(at),
      child: Material(elevation: 8, borderRadius: BorderRadius.circular(16), clipBehavior: Clip.antiAlias, child: content),
    ),
  );
}

class _Beside extends SingleChildLayoutDelegate {
  const _Beside(this.at);
  final Offset at;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(minWidth: _editorWidth, maxWidth: _editorWidth, maxHeight: constraints.maxHeight - 16);

  @override
  Offset getPositionForChild(Size size, Size child) =>
      Offset(at.dx - child.width - 32, at.dy.clamp(8, (size.height - child.height - 8).clamp(8, double.infinity)).toDouble());

  @override
  bool shouldRelayout(_Beside old) => old.at != at;
}

class _Editor extends StatelessWidget {
  const _Editor({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
            ]),
            child,
          ]),
        ),
      );
}

/// One setting in an editor: its name, its value, and a cross that takes the value off.
class _Setting extends StatelessWidget {
  const _Setting({required this.icon, required this.name, this.value, this.none = 'None', this.onTap, this.onClear});
  final IconData icon;
  final String name;
  final String? value;
  final String none;
  final VoidCallback? onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      horizontalTitleGap: 12,
      minLeadingWidth: 22,
      enabled: onTap != null,
      leading: Icon(icon, size: 21),
      title: Row(children: [
        Text(name),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            value ?? none,
            textAlign: TextAlign.end,
            style: value == null ? TextStyle(color: onTap == null ? null : cs.onSurfaceVariant) : TextStyle(color: cs.primary, fontWeight: FontWeight.w500),
          ),
        ),
      ]),
      // The room of the cross is always kept, so the values stay in line.
      trailing: value == null || onClear == null ? const SizedBox(width: 40) : _Cross(tooltip: 'Remove ${name.toLowerCase()}', onPressed: onClear!),
      onTap: onTap,
    );
  }
}

class _Cross extends StatelessWidget {
  const _Cross({required this.tooltip, required this.onPressed});
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 40,
        child: IconButton(tooltip: tooltip, padding: EdgeInsets.zero, icon: const Icon(Icons.close, size: 18), onPressed: onPressed),
      );
}

/// Everything about when: date, time, how long it takes, repeat and deadline.
class _WhenEditor extends StatelessWidget {
  const _WhenEditor({required this.taskId});
  final String taskId;

  @override
  Widget build(BuildContext context) {
    final repo = AppScope.repoOf(context);
    return Live<Task?>(
      id: taskId,
      create: () => repo.watchTask(taskId),
      builder: (context, task) => task == null ? const SizedBox(height: 280) : _settings(context, repo, task),
    );
  }

  Widget _settings(BuildContext context, Repo repo, Task task) {
    final now = repo.now;
    final dated = task.dueDate != null;
    Future<void> save(Future<void> Function() f) => guarded(context, f);
    return Column(children: [
      _Setting(
        icon: Icons.event_outlined,
        name: 'Date',
        value: dated ? dueLabel(task.dueDate!, now) : null,
        onTap: () async {
          final d = await _pickDate(context, now, task.dueDate);
          if (d != null && context.mounted) await save(() => repo.updateTask(taskId, dueDate: Value(d)));
        },
        onClear: () => save(() => repo.updateTask(taskId, dueDate: const Value(null), dueTime: const Value(null), recurrence: const Value(null))),
      ),
      _Setting(
        icon: Icons.schedule,
        name: 'Time',
        value: task.dueTime == null ? null : timeText(context, task.dueTime!),
        onTap: !dated
            ? null
            : () async {
                final m = await pickTimeMinutes(context, initial: task.dueTime == null ? null : parseClock(task.dueTime!));
                if (m != null && context.mounted) await save(() => repo.updateTask(taskId, dueTime: Value(formatTime(m))));
              },
        onClear: () => save(() => repo.updateTask(taskId, dueTime: const Value(null))),
      ),
      _Setting(
        icon: Icons.timer_outlined,
        name: 'Takes',
        none: 'Not set',
        value: task.durationMinutes == null ? null : formatDuration(task.durationMinutes!),
        onTap: () async {
          final m = await showDurationDialog(context, initial: task.durationMinutes);
          if (m != null && context.mounted) await save(() => repo.updateTask(taskId, durationMinutes: Value(m == 0 ? null : m)));
        },
        onClear: () => save(() => repo.updateTask(taskId, durationMinutes: const Value(null))),
      ),
      _Setting(
        icon: Icons.repeat,
        name: 'Repeat',
        none: 'Never',
        value: task.recurrence,
        onTap: !dated
            ? null
            : () async {
                final r = await showRepeatDialog(context, initial: task.recurrence);
                if (r != null && context.mounted) await save(() => repo.updateTask(taskId, recurrence: Value(r.isEmpty ? null : r)));
              },
        onClear: () => save(() => repo.updateTask(taskId, recurrence: const Value(null))),
      ),
      _Setting(
        icon: Icons.flag_circle_outlined,
        name: 'Deadline',
        value: task.deadline == null ? null : dueLabel(task.deadline!, now),
        onTap: () async {
          final d = await _calendar(context, now, task.deadline, help: 'Deadline');
          if (d != null && context.mounted) await save(() => repo.updateTask(taskId, deadline: Value(d)));
        },
        onClear: () => save(() => repo.updateTask(taskId, deadline: const Value(null))),
      ),
    ]);
  }

  /// The usual days in one tap, or any other from a calendar.
  Future<String?> _pickDate(BuildContext context, DateTime now, String? current) async {
    final today = dateOnly(now);
    String day(int n) => formatDate(DateTime(today.year, today.month, today.day + n));
    final picked = await pickFromList<String>(
      context,
      'Date',
      [(day(0), 'Today'), (day(1), 'Tomorrow'), (day(8 - today.weekday), 'Next Monday'), ('', 'Pick a date…')],
      selected: current,
    );
    if (picked != '' || !context.mounted) return picked;
    return _calendar(context, now, current);
  }

  Future<String?> _calendar(BuildContext context, DateTime now, String? current, {String? help}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: (current == null ? null : parseIsoDate(current)) ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 10),
      helpText: help,
    );
    return picked == null ? null : formatDate(picked);
  }
}

/// Everything about being reminded: at a time, at a place, and how loudly.
class _RemindEditor extends StatelessWidget {
  const _RemindEditor({required this.taskId});
  final String taskId;

  @override
  Widget build(BuildContext context) {
    final catalog = AppScope.of(context);
    final repo = catalog.repo;
    return Live<Task?>(
      id: taskId,
      create: () => repo.watchTask(taskId),
      builder: (context, task) => task == null
          ? const SizedBox(height: 280)
          : _Reminders(taskId: taskId, builder: (context, reminders, atPlaces) => _settings(context, catalog, task, reminders, atPlaces)),
    );
  }

  Widget _settings(BuildContext context, Catalog catalog, Task task, List<Reminder> reminders, List<LocationReminder> atPlaces) {
    final repo = catalog.repo;
    final cs = Theme.of(context).colorScheme;
    final automatic = automaticReminderText(task, reminders, catalog.autoReminderMinutes);

    Widget item(IconData icon, String text, {VoidCallback? onRemove}) => ListTile(
          contentPadding: EdgeInsets.zero,
          horizontalTitleGap: 12,
          minLeadingWidth: 22,
          leading: Icon(icon, size: 21),
          title: Text(text),
          trailing: onRemove == null ? null : _Cross(tooltip: 'Remove $text', onPressed: onRemove),
        );
    Widget add(String text, VoidCallback onTap) => ListTile(
          contentPadding: EdgeInsets.zero,
          horizontalTitleGap: 12,
          minLeadingWidth: 22,
          iconColor: cs.primary,
          textColor: cs.primary,
          leading: const Icon(Icons.add, size: 21),
          title: Text(text, style: const TextStyle(fontWeight: FontWeight.w500)),
          onTap: onTap,
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (automatic != null) item(Icons.schedule, automatic),
      for (final r in reminders)
        item(Icons.schedule, ReminderSpec.decode(r.spec)?.describe(use24h: catalog.use24h) ?? r.spec, onRemove: () => repo.removeReminder(r.id)),
      for (final r in atPlaces) item(Icons.place_outlined, placeReminderText(r, catalog.places), onRemove: () => repo.removeLocationReminder(r.id)),
      add('At a time', () async {
        final spec = await showReminderDialog(context, hasDueTime: task.dueTime != null);
        if (spec != null) await repo.addReminder(taskId, spec);
      }),
      add('At a place', () => addLocationReminder(context, taskId)),
      Padding(
        padding: const EdgeInsets.only(top: 12, right: 8),
        child: AlertChoice(alert: task.alert, onChanged: (a) => guarded(context, () => repo.setAlert(taskId, a))),
      ),
    ]);
  }
}
