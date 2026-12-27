import 'package:flutter/material.dart';
import 'package:taskflow_core/reminder.dart';

import 'catalog.dart';
import 'common.dart';
import 'notification_controls.dart';

/// Chooses how a task's reminders alert: a notification, or an alarm that rings until it is answered (and can read
/// the title aloud). Choosing the alarm asks for what the phone needs to let it ring.
class AlertChips extends StatelessWidget {
  const AlertChips({super.key, required this.alert, required this.onChanged});

  final TaskAlert alert;
  final ValueChanged<TaskAlert> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 4, children: [
        ChoiceChip(
          key: const Key('alert-notification'),
          label: const Text('Notification'),
          selected: !alert.rings,
          onSelected: (_) => onChanged(const TaskAlert()),
        ),
        ChoiceChip(
          key: const Key('alert-alarm'),
          avatar: const Icon(Icons.alarm, size: 16),
          showCheckmark: false,
          label: const Text('Alarm'),
          selected: alert.rings,
          onSelected: (_) {
            if (alert.rings) return;
            onChanged(const TaskAlert(mode: AlertMode.alarm));
            prepareAlarms(context);
          },
        ),
        if (alert.rings)
          FilterChip(
            key: const Key('alert-speak'),
            label: const Text('Read aloud'),
            selected: alert.speakTitle,
            onSelected: (on) => onChanged(TaskAlert(mode: AlertMode.alarm, speakTitle: on)),
          ),
      ]);
}

/// Asks for what a ringing reminder needs, once the person has chosen one: notifications and exact alarms, then (after
/// a word on why) the alarm screen over the lock screen. Whatever stays off, the reminder still alerts as well as the
/// phone allows; a short message says what is missing.
Future<void> prepareAlarms(BuildContext context) async {
  final controls = AppScope.of(context).notifications;
  if (controls == null) return;
  var ready = await controls.alarmReadiness();
  if (ready == null || !context.mounted) return;
  if (!ready.notifications || !ready.exact) {
    await controls.requestPermissions();
    ready = await controls.alarmReadiness();
    if (ready == null || !context.mounted) return;
  }
  if (ready.notifications && !ready.fullScreen) {
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.alarm),
        title: const Text('Show alarms over the lock screen?'),
        scrollable: true,
        content: const Text(
          'ToDoz can open a page with large Done, Snooze and Dismiss buttons when an alarm rings, also while the phone is locked. '
          'Android asks you to allow this on the next screen.\n\nWithout it the alarm still rings, and you answer it from its notification.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Continue')),
        ],
      ),
    );
    if (open == true) await controls.openFullScreenSettings();
    return;
  }
  final problem = ready.problem;
  if (problem != null) showMessage(context, problem);
}

/// In Settings: whether alarms can ring, the way to put it right, and a sample alarm.
class AlarmTile extends StatefulWidget {
  const AlarmTile({super.key});

  @override
  State<AlarmTile> createState() => _AlarmTileState();
}

class _AlarmTileState extends State<AlarmTile> with WidgetsBindingObserver {
  AlarmReadiness? _ready;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh(); // back from the phone's settings
  }

  Future<void> _refresh() async {
    final ready = await AppScope.of(context).notifications?.alarmReadiness();
    if (mounted) setState(() => _ready = ready);
  }

  @override
  Widget build(BuildContext context) {
    final ready = _ready;
    if (ready == null) return const SizedBox.shrink(); // no phone alarms here
    final controls = AppScope.of(context).notifications;
    final problem = ready.problem;
    return ListTile(
      leading: Icon(problem == null ? Icons.alarm_on : Icons.warning_amber_rounded, color: problem == null ? Colors.green : Colors.orange),
      title: Text(problem == null ? 'Alarm reminders can ring' : 'Alarm reminders need attention'),
      subtitle: Text(problem ?? 'Set a task to Alarm and its reminders ring until you answer them, also on vibrate and without a connection.'),
      trailing: TextButton(
        key: const Key('test-alarm'),
        onPressed: ready.notifications ? () => controls?.testAlarm(speak: true) : null,
        child: const Text('Test'),
      ),
      onTap: problem == null
          ? null
          : () async {
              await prepareAlarms(context);
              if (mounted) await _refresh();
            },
    );
  }
}
