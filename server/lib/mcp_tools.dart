/// The tools an AI assistant gets from the ToDoz server (see mcp.dart for the protocol around them): add, find, read,
/// change, reopen and delete tasks, and manage projects, sections and labels. Every tool works on one person's data
/// through [UserModel], the same code the REST API uses, so what an assistant does shows in the apps at their next sync.
library;

import 'dart:convert';

import 'package:taskflow_core/date_parser.dart';
import 'package:taskflow_core/location.dart';
import 'package:taskflow_core/reminder.dart' show AlertMode;

import 'model.dart';

const maxListedTasks = 100;
const maxBulkTasks = 50;

/// A failure the assistant should see as a tool error (not a protocol error).
class McpToolFailure implements Exception {
  McpToolFailure(this.message);
  final String message;
}

class McpTool {
  McpTool(this.name, this.title, this.description, this.properties, {this.required = const [], this.writes = false, this.destructive = false});
  final String name;
  final String title;
  final String description;
  final Map<String, Object?> properties;
  final List<String> required;
  final bool writes;

  /// Deletes things (to the trash). Clients use this to ask the owner first.
  final bool destructive;

  Map<String, Object?> toJson() => {
        'name': name,
        'title': title,
        'description': description,
        'inputSchema': {'type': 'object', 'properties': properties, if (required.isNotEmpty) 'required': required},
        'annotations': {'title': title, 'readOnlyHint': !writes, 'destructiveHint': destructive, 'openWorldHint': false},
      };
}

// ---------------------------------------------------------------------------------------------------------------------
// Tool descriptions
// ---------------------------------------------------------------------------------------------------------------------

Map<String, Object?> _str(String description) => {'type': 'string', 'description': description};
Map<String, Object?> _nullableStr(String description) => {'type': ['string', 'null'], 'description': description};
Map<String, Object?> _bool(String description) => {'type': 'boolean', 'description': description};
Map<String, Object?> _int(String description) => {'type': 'integer', 'description': description};

final _projectProp = _str('Project name or id (see list_projects). Leave out for the Inbox. A #Project written in the text takes priority.');
final _nowProp = _str('The owner\'s current local date and time like 2026-10-23T14:30, if you know it, so "today" and "tomorrow" mean theirs.');
final _taskIdProp = _str('The id of the task, from list_tasks, get_task or add_task.');
final _atomicProp = _bool(
    'true: all or nothing, so if any item fails nothing is saved. false (default): an item that fails is listed under "failed" and the others are saved.');

final _locationProp = {
  'type': ['object', 'null'],
  'description': 'Remind at a place: the owner\'s Android phone watches it, also while ToDoz is closed. Give lat and lng, or a full '
      'Google Maps link as url, or only the name of a place the owner has saved. Replaces the location the task has; null '
      'removes it. The task needs no due date for this.',
  'properties': {
    'name': _str('What the place is called, e.g. "Ramada Hotel". Shown in the reminder: "You arrived at ...".'),
    'lat': {'type': 'number', 'minimum': -90, 'maximum': 90, 'description': 'Latitude in degrees.'},
    'lng': {'type': 'number', 'minimum': -180, 'maximum': 180, 'description': 'Longitude in degrees.'},
    'radius_m': {
      'type': 'integer',
      'minimum': minRadiusMeters,
      'maximum': maxRadiusMeters,
      'description': 'How close counts as being there, in metres (default $defaultLinkRadiusMeters; a saved place keeps its own).',
    },
    'trigger': {'type': 'string', 'enum': ['enter', 'exit'], 'default': 'enter', 'description': '"enter" reminds on arriving, "exit" on leaving.'},
    'url': _str('A full Google Maps link, instead of lat and lng. Short maps.app.goo.gl links do not work: they hold no coordinates.'),
  },
  'additionalProperties': false,
};

/// How a task reminds: where, and how loudly. Shared by every tool that makes or changes a task.
final Map<String, Object?> _alertProps = {
  'location': _locationProp,
  'alert_mode': {
    'type': 'string',
    'enum': [for (final m in AlertMode.values) m.name],
    'description': 'How this task\'s reminders (at a time or a place) alert. "notification" (the default) is an ordinary notification. '
        '"alarm" rings on the Android phone like an alarm clock, with a full screen, until it is answered: use it when the owner must not '
        'miss it, for example while driving. It needs a due time, a reminder or a location to go off.',
  },
  'speak_title': _bool('With alert_mode "alarm": also read the title aloud. Good for driving.'),
};

/// The fields update_task and bulk_update_tasks can change. `null` clears a date, time, repeat, deadline, duration,
/// section, parent or location.
final Map<String, Object?> _changeProps = {
  'title': _str('New title.'),
  'description': _str('New notes (replaces the old; an empty text clears them).'),
  'priority': _int('1 (most urgent) to 4 (none).'),
  'due_date': _nullableStr('Due date as YYYY-MM-DD, or null to clear the date (this also clears the time and repeat).'),
  'due_time': _nullableStr('Due time as HH:MM (24 hours), or null for a task without a time. The task needs a due date.'),
  'recurrence': _nullableStr('A repeat such as "every monday" or "every 2 weeks", or null to stop repeating. The task needs a due date.'),
  'deadline': _nullableStr('A hard deadline as YYYY-MM-DD, or null to clear it.'),
  'duration_minutes': {'type': ['integer', 'null'], 'description': 'How long it takes in minutes (1 to 14400), or null.'},
  'project_id': _nullableStr('Move to this project (name or id; "Inbox" or null for the Inbox). Subtasks move with the task.'),
  'section_id': _nullableStr('Put in this section (name or id, looked up in the task\'s project), or null for none.'),
  'parent_id': _nullableStr('Make it a subtask of this task (id), or null to make it a top-level task again.'),
  'labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The full list of label names the task should have (replaces the current ones).'},
  'add_labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Label names to add, keeping the others.'},
  'remove_labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Label names to take off, keeping the others.'},
  ..._alertProps,
};

/// What a task made by bulk_create_tasks can carry besides its Quick Add line (the project is its own field there).
final Map<String, Object?> _newTaskProps = {..._changeProps}..remove('project_id')..remove('parent_id');

final mcpTools = <McpTool>[
  McpTool(
    'add_task',
    'Add a task',
    'Add a task to ToDoz from a Quick Add line. The line is understood the way the ToDoz apps understand it: dates and times '
        '("tomorrow 5pm", "every monday"), priority (p1 is most urgent, p4 least), #Project, %label, and /Section. '
        'Example: "Submit revisions tomorrow 4pm p1 #Research %writing". A full Google Maps link in the line becomes a location '
        'reminder. Give location to remind at a place, and alert_mode "alarm" for one that must not be missed. Returns the task that '
        'was created.',
    {
      'text': _str('The Quick Add line, e.g. "Buy milk tomorrow 5pm p2 #Home".'),
      'project': _projectProp,
      ..._alertProps,
      'local_now': _nowProp,
    },
    required: ['text'],
    writes: true,
  ),
  McpTool(
    'parse_preview',
    'Preview a Quick Add line',
    'Show what a Quick Add line would become (title, due date and time, priority, labels, project) without saving anything. '
        'Use it to check a date or project before add_task when unsure.',
    {
      'text': _str('The Quick Add line to interpret.'),
      'project': _projectProp,
      'local_now': _nowProp,
    },
    required: ['text'],
  ),
  McpTool(
    'get_workspace_overview',
    'Overview of everything',
    'Start here: all projects (with how many open tasks each has), all sections and all labels, plus the counts of open, '
        'overdue, due-today and Inbox tasks, in ONE call. Add include_tasks to also get those task lists (at most 50 each).',
    {
      'include_tasks': {
        'type': 'array',
        'items': {'type': 'string', 'enum': ['overdue', 'today', 'inbox']},
        'description': 'Which task lists to include: "overdue", "today" and/or "inbox" (open tasks in the Inbox). Leave out for counts only.',
      },
      'include_archived': _bool('Also list archived projects.'),
      'local_now': _nowProp,
    },
  ),
  McpTool(
    'list_tasks',
    'Find tasks',
    'List or search tasks. By default only open tasks, soonest due first (tasks without a date last). Combine any filters: '
        'status ("open", "completed" or "all", to check what is already done), query (words in the title or notes), when '
        '(overdue, today, tomorrow, next_7_days, no_due_date), due_date, due_after and due_before (both inclusive), '
        'priority, project_id, section_id, parent_id (the subtasks of a task), label, has_recurrence. To look across '
        'several things in ONE call use task_ids (fetch exactly these tasks), project_ids (any of these projects) and '
        'labels (any of these labels, or all of them with match_all). '
        'Each task carries project_name, section_name, label names and created_at, updated_at, completed_at. '
        'Up to 100 come back at a time; use offset for the next page.',
    {
      'status': _str('"open" (default), "completed" or "all".'),
      'query': _str('Only tasks whose title or notes contain all these words (any capitals).'),
      'when': _str('"overdue" (open tasks due before today), "today", "tomorrow", "next_7_days" (today up to 7 days ahead) or "no_due_date".'),
      'due_date': _str('Only tasks due on this date, as YYYY-MM-DD.'),
      'due_after': _str('Only tasks due on or after this date (YYYY-MM-DD).'),
      'due_before': _str('Only tasks due on or before this date (YYYY-MM-DD).'),
      'priority': _int('Only tasks with this priority, 1 (most urgent) to 4.'),
      'project_id': _str('Only tasks in this project (a name or an id from list_projects).'),
      'section_id': _str('Only tasks in this section (a name or an id; a name is looked up in project_id if given).'),
      'parent_id': _str('Only the subtasks of this task (its id).'),
      'label': _str('Only tasks with this label (without the % or @).'),
      'task_ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Fetch exactly these tasks (at most $maxListedTasks). Status then defaults to "all"; ids that do not exist come back under "missing".'},
      'project_ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Only tasks in any of these projects (names or ids). Can be combined with project_id.'},
      'labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Label names (without % or @). Tasks with any of them, or with all of them when match_all is true. Can be combined with label.'},
      'match_all': _bool('With labels: only tasks that have every one of them.'),
      'has_recurrence': _bool('true for repeating tasks only, false for tasks that do not repeat.'),
      'limit': _int('How many to return, 1 to $maxListedTasks (default $maxListedTasks).'),
      'offset': _int('How many to skip, for the next page.'),
      'local_now': _nowProp,
    },
  ),
  McpTool(
    'get_task',
    'Get one task',
    'Everything about one task: title, notes, due date and time, repeat, priority, labels, project and section names, '
        'subtasks, location reminder, alert mode, comments, timestamps and whether it is done.',
    {'task_id': _taskIdProp},
    required: ['task_id'],
  ),
  McpTool(
    'update_task',
    'Change a task',
    'Edit any field of an existing task: title, notes, due date and time, repeat, priority, project, section, parent '
        '(make it a subtask, or a top-level task again), labels, location reminder and alert mode. Only the fields you give '
        'change. Pass null to clear a date, time, repeat, deadline, section, parent or location. Projects, sections and labels can be given by name.',
    {'task_id': _taskIdProp, ..._changeProps},
    required: ['task_id'],
    writes: true,
  ),
  McpTool(
    'complete_task',
    'Complete a task',
    'Mark a task as done. Repeating tasks move on to their next date. Get the task id from list_tasks.',
    {
      'task_id': _taskIdProp,
      'with_subtasks': _bool('Also complete the task\'s subtasks.'),
    },
    required: ['task_id'],
    writes: true,
  ),
  McpTool(
    'reopen_task',
    'Reopen a completed task',
    'Mark a completed task as open again. Find it with list_tasks and status "completed".',
    {'task_id': _taskIdProp},
    required: ['task_id'],
    writes: true,
  ),
  McpTool(
    'delete_task',
    'Delete a task',
    'Move a task to the trash (the apps keep deleted items for 30 days). This is not the same as completing it. '
        'Ask the owner first unless they clearly asked for the deletion. Its subtasks go too, unless with_subtasks is false: '
        'then they move up one level instead.',
    {
      'task_id': _taskIdProp,
      'with_subtasks': _bool('true (default) also deletes the subtasks; false keeps them and lifts them up one level.'),
    },
    required: ['task_id'],
    writes: true,
    destructive: true,
  ),
  McpTool(
    'bulk_create_tasks',
    'Add several tasks',
    'Add up to $maxBulkTasks tasks in one call; prefer this to calling add_task repeatedly. Each item is a Quick Add line '
        '("Buy milk tomorrow 5pm p2 #Home %errands") and may also carry any field update_task takes (description, labels, '
        'priority, due_date, section_id, location, alert_mode...). Results: "created" (the new tasks) and "failed" (items that could not be added).',
    {
      'tasks': {
        'type': 'array',
        'description': 'The tasks to add, at most $maxBulkTasks. A plain Quick Add string is also accepted in place of an object.',
        'items': {
          'type': 'object',
          'properties': {
            'text': _str('The Quick Add line.'),
            'project': _projectProp,
            ..._newTaskProps,
          },
          'required': ['text'],
        },
      },
      'project': _str('Project for every item that does not name its own (name or id). Leave out for the Inbox.'),
      'atomic': _atomicProp,
      'local_now': _nowProp,
    },
    required: ['tasks'],
    writes: true,
  ),
  McpTool(
    'bulk_update_tasks',
    'Change several tasks',
    'Change up to $maxBulkTasks tasks in one call; prefer this to calling update_task repeatedly. Either give task_ids '
        'with one "changes" object applied to all of them (move them, set a priority, add or remove a label, push the date), '
        'or give "items" to change each task differently. Changes take the same fields as update_task, including '
        'project_id (null moves to the Inbox) and labels / add_labels / remove_labels. If any id does not exist nothing is '
        'changed; a task that cannot take the change is listed under "failed" and the others are still updated '
        '(unless atomic is true).',
    {
      'task_ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The task ids, at most $maxBulkTasks. Use with changes.'},
      'changes': {'type': 'object', 'properties': _changeProps, 'description': 'The fields to change on every task in task_ids, as in update_task.'},
      'items': {
        'type': 'array',
        'description': 'Instead of task_ids and changes: one change per task, at most $maxBulkTasks.',
        'items': {
          'type': 'object',
          'properties': {'task_id': _taskIdProp, 'changes': {'type': 'object', 'properties': _changeProps}},
          'required': ['task_id', 'changes'],
        },
      },
      'atomic': _atomicProp,
    },
    writes: true,
  ),
  McpTool(
    'bulk_complete_tasks',
    'Complete or reopen several tasks',
    'Mark up to $maxBulkTasks tasks done in one call, or open again with completed: false; prefer this to calling '
        'complete_task repeatedly. Repeating tasks move on to their next date. If any id does not exist nothing is changed.',
    {
      'task_ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The task ids, at most $maxBulkTasks.'},
      'completed': _bool('true (default) completes the tasks; false reopens them.'),
      'with_subtasks': _bool('When completing, also complete their subtasks.'),
      'atomic': _atomicProp,
    },
    required: ['task_ids'],
    writes: true,
  ),
  McpTool(
    'bulk_delete_tasks',
    'Delete several tasks',
    'Move up to $maxBulkTasks tasks, and their subtasks, to the trash in one call. If any id does not exist nothing is '
        'deleted. Ask the owner first, and say which tasks.',
    {'task_ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The task ids, at most $maxBulkTasks.'}},
    required: ['task_ids'],
    writes: true,
    destructive: true,
  ),
  McpTool(
    'list_projects',
    'List projects',
    'List the ToDoz projects with their ids (the Inbox is included). Use the ids or names with add_task, list_tasks and update_task.',
    {'include_archived': _bool('Also list archived projects.')},
  ),
  McpTool(
    'create_project',
    'Create a project',
    'Make a new project, optionally inside another project (up to 3 levels).',
    {
      'name': _str('The project name.'),
      'parent_id': _str('Put it inside this project (name or id).'),
      'color': {'type': ['string', 'integer'], 'description': 'A colour like "#57927C".'},
      'is_favorite': _bool('Show it among the favourites.'),
    },
    required: ['name'],
    writes: true,
  ),
  McpTool(
    'bulk_create_projects',
    'Create several projects',
    'Make up to $maxBulkTasks projects in one call; prefer this to calling create_project repeatedly. They are made in '
        'order, so a later item can name an earlier one as its parent.',
    {
      'projects': {
        'type': 'array',
        'description': 'The projects, at most $maxBulkTasks. A plain name string is also accepted in place of an object.',
        'items': {
          'type': 'object',
          'properties': {
            'name': _str('The project name.'),
            'parent_id': _str('Put it inside this project (name or id).'),
            'color': {'type': ['string', 'integer'], 'description': 'A colour like "#57927C".'},
            'is_favorite': _bool('Show it among the favourites.'),
          },
          'required': ['name'],
        },
      },
      'atomic': _atomicProp,
    },
    required: ['projects'],
    writes: true,
  ),
  McpTool(
    'update_project',
    'Change a project',
    'Rename, recolour, favourite or archive a project. The Inbox cannot be changed.',
    {
      'project_id': _str('The project (name or id).'),
      'name': _str('New name.'),
      'color': {'type': ['string', 'integer'], 'description': 'A colour like "#57927C".'},
      'is_favorite': _bool('Favourite or not.'),
      'is_archived': _bool('Archive (hide) or bring back.'),
    },
    required: ['project_id'],
    writes: true,
  ),
  McpTool(
    'delete_project',
    'Delete a project',
    'Move a project to the trash. Its tasks go to the Inbox unless delete_tasks is true, and its sections are deleted. '
        'The Inbox cannot be deleted. Ask the owner first.',
    {
      'project_id': _str('The project (name or id).'),
      'delete_tasks': _bool('Also delete the project\'s tasks instead of moving them to the Inbox.'),
    },
    required: ['project_id'],
    writes: true,
    destructive: true,
  ),
  McpTool(
    'list_sections',
    'List sections',
    'List the sections of one project, or of every project when project_id is left out.',
    {'project_id': _str('Only this project\'s sections (name or id).')},
  ),
  McpTool(
    'create_section',
    'Create a section',
    'Add a section to a project.',
    {'project_id': _str('The project (name or id).'), 'name': _str('The section name.')},
    required: ['project_id', 'name'],
    writes: true,
  ),
  McpTool(
    'update_section',
    'Rename a section',
    'Rename a section.',
    {
      'section_id': _str('The section (id, or its name together with project_id).'),
      'project_id': _str('The section\'s project, to find it by name.'),
      'name': _str('The new name.'),
    },
    required: ['section_id', 'name'],
    writes: true,
  ),
  McpTool(
    'delete_section',
    'Delete a section',
    'Delete a section. Its tasks stay in the project, without a section. Ask the owner first.',
    {
      'section_id': _str('The section (id, or its name together with project_id).'),
      'project_id': _str('The section\'s project, to find it by name.'),
    },
    required: ['section_id'],
    writes: true,
    destructive: true,
  ),
  McpTool('list_labels', 'List labels', 'List all labels with their ids and colours.', {}),
  McpTool(
    'create_label',
    'Create a label',
    'Make a label. If one with that name exists it is returned instead of a duplicate.',
    {
      'name': _str('The label name (without the % or @).'),
      'color': {'type': ['string', 'integer'], 'description': 'A colour like "#8D75B4".'},
    },
    required: ['name'],
    writes: true,
  ),
  McpTool(
    'bulk_create_labels',
    'Create several labels',
    'Make up to $maxBulkTasks labels in one call; prefer this to calling create_label repeatedly. A label that already '
        'exists is returned instead of a duplicate.',
    {
      'labels': {
        'type': 'array',
        'description': 'The labels, at most $maxBulkTasks. A plain name string is also accepted in place of an object.',
        'items': {
          'type': 'object',
          'properties': {
            'name': _str('The label name (without the % or @).'),
            'color': {'type': ['string', 'integer'], 'description': 'A colour like "#8D75B4".'},
          },
          'required': ['name'],
        },
      },
      'atomic': _atomicProp,
    },
    required: ['labels'],
    writes: true,
  ),
  McpTool(
    'update_label',
    'Change a label',
    'Rename or recolour a label. Every task that has it shows the new name.',
    {
      'label_id': _str('The label (name or id).'),
      'name': _str('New name.'),
      'color': {'type': ['string', 'integer'], 'description': 'A colour like "#8D75B4".'},
      'is_favorite': _bool('Favourite or not.'),
    },
    required: ['label_id'],
    writes: true,
  ),
  McpTool(
    'delete_label',
    'Delete a label',
    'Delete a label; it comes off every task that had it. Ask the owner first.',
    {'label_id': _str('The label (name or id).')},
    required: ['label_id'],
    writes: true,
    destructive: true,
  ),
];

// ---------------------------------------------------------------------------------------------------------------------
// Reading what the assistant sent
// ---------------------------------------------------------------------------------------------------------------------

String? _text(Map<String, Object?> args, String name, {bool required = false, int max = 2000}) {
  final v = args[name];
  if (v == null || (v is String && v.trim().isEmpty)) {
    if (required) throw McpToolFailure('$name is required');
    return null;
  }
  if (v is! String) throw McpToolFailure('$name must be text');
  if (v.length > max) throw McpToolFailure('$name is too long');
  return v.trim();
}

String _asText(Object? v, String name, {int max = 20000}) {
  if (v is! String) throw McpToolFailure('$name must be text');
  if (v.length > max) throw McpToolFailure('$name is too long');
  return v;
}

int? _whole(Map<String, Object?> args, String name, {required int min, required int max, String? hint}) {
  final v = args[name];
  if (v == null) return null;
  final n = v is int ? v : (v is double && v == v.truncateToDouble() ? v.toInt() : null);
  if (n == null || n < min || n > max) throw McpToolFailure('$name must be a whole number from $min to $max${hint ?? ''}');
  return n;
}

bool? _flag(Map<String, Object?> args, String name) {
  final v = args[name];
  if (v == null) return null;
  if (v is! bool) throw McpToolFailure('$name must be true or false');
  return v;
}

String? _isoDate(Map<String, Object?> args, String name) {
  final v = _text(args, name, max: 10);
  if (v == null) return null;
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v) || parseIsoDate(v) == null) throw McpToolFailure('$name must look like 2026-10-23');
  return v;
}

List<String> _names(Object? v, String name) {
  if (v is! List || v.any((e) => e is! String)) throw McpToolFailure('$name must be a list of names');
  return v.cast<String>();
}

/// The owner's local "now" as the Quick Add parser wants it, or null to use the server's clock.
DateTime? _localNow(Map<String, Object?> args) {
  final raw = _text(args, 'local_now', max: 40);
  if (raw == null) return null;
  final d = DateTime.tryParse(raw);
  if (d == null) throw McpToolFailure('local_now must look like 2026-10-23T14:30');
  return DateTime(d.year, d.month, d.day, d.hour, d.minute);
}

String _todayIso(UserModel m, Map<String, Object?> args) {
  final n = _localNow(args) ?? m.now;
  return formatDate(DateTime(n.year, n.month, n.day));
}

String _plusDays(String iso, int days) {
  final d = parseIsoDate(iso)!;
  return formatDate(DateTime(d.year, d.month, d.day + days));
}

/// A colour as the apps store it: a number, or "#RRGGBB" / "#AARRGGBB" written out.
int? _color(Map<String, Object?> args) {
  final v = args['color'];
  if (v == null) return null;
  if (v is int) return v;
  if (v is String) {
    final hex = v.trim().replaceFirst('#', '');
    final n = int.tryParse(hex, radix: 16);
    if (n != null && hex.length == 6) return 0xFF000000 | n;
    if (n != null && hex.length == 8) return n;
  }
  throw McpToolFailure('color must be written like #57927C');
}

// ---------------------------------------------------------------------------------------------------------------------
// Finding projects, sections and labels by name or id
// ---------------------------------------------------------------------------------------------------------------------

/// A project given by id or name, as an id; null for the Inbox when nothing is given.
String? _project(UserModel m, String? ref) {
  if (ref == null) return null;
  final all = m.projects();
  for (final p in all) {
    if (p['id'] == ref) return ref;
  }
  final named = [
    for (final p in all)
      if (p['is_archived'] != true && (p['name'] as String? ?? '').toLowerCase() == ref.toLowerCase()) p['id'] as String,
  ];
  if (named.length == 1) return named.single;
  if (named.length > 1) throw McpToolFailure('More than one project is called "$ref". Use list_projects and pass the project id.');
  final names = [for (final p in all) if (p['is_archived'] != true) p['name']].join(', ');
  throw McpToolFailure('No project called "$ref". Projects: $names.');
}

String _section(UserModel m, String ref, {String? projectId}) {
  final all = m.sections(projectId: projectId);
  for (final s in all) {
    if (s['id'] == ref) return ref;
  }
  final named = [for (final s in all) if ((s['name'] as String? ?? '').toLowerCase() == ref.toLowerCase()) s['id'] as String];
  if (named.length == 1) return named.single;
  if (named.length > 1) throw McpToolFailure('More than one section is called "$ref". Pass project_id, or the section id from list_sections.');
  final names = [for (final s in all) s['name']].join(', ');
  throw McpToolFailure('No section called "$ref".${projectId == null ? '' : ' Sections in that project: $names.'}');
}

String _label(UserModel m, String ref) {
  final all = m.labels();
  for (final l in all) {
    if (l['id'] == ref) return ref;
  }
  final bare = ref.replaceFirst(RegExp(r'^[%@]'), '').toLowerCase();
  for (final l in all) {
    if ((l['name'] as String).toLowerCase() == bare) return l['id'] as String;
  }
  throw McpToolFailure('No label called "$ref". Labels: ${[for (final l in all) l['name']].join(', ')}.');
}

// ---------------------------------------------------------------------------------------------------------------------
// What goes back to the assistant
// ---------------------------------------------------------------------------------------------------------------------

/// Project and section names for a whole answer, looked up once.
class _Names {
  _Names(UserModel m) {
    for (final p in m.projects()) {
      projects[p['id'] as String] = (p['name'] as String?) ?? '';
    }
    for (final s in m.sections()) {
      sections[s['id'] as String] = (s['name'] as String?) ?? '';
    }
  }
  final projects = <String, String>{};
  final sections = <String, String>{};
}

Map<String, Object?> _summary(_Names n, Map<String, Object?> t) => {
      'id': t['id'],
      'title': t['title'],
      'project_id': t['project_id'],
      if (n.projects[t['project_id']] != null) 'project_name': n.projects[t['project_id']],
      if (t['section_id'] != null) 'section_id': t['section_id'],
      if (n.sections[t['section_id']] != null) 'section_name': n.sections[t['section_id']],
      if (t['parent_id'] != null) 'parent_id': t['parent_id'],
      'priority': t['priority'],
      if (t['due'] != null) 'due': t['due'],
      if (t['deadline'] != null) 'deadline': t['deadline'],
      if (t['duration_minutes'] != null) 'duration_minutes': t['duration_minutes'],
      'labels': t['labels'],
      if (t['location'] != null) 'location': t['location'],
      if (t['locations'] != null) 'locations': t['locations'],
      'alert_mode': t['alert_mode'],
      if (t['speak_title'] == true) 'speak_title': true,
      if ((t['description'] as String?)?.isNotEmpty ?? false) 'description': t['description'],
      'is_completed': t['is_completed'] == true,
      if (t['completed_at'] != null) 'completed_at': t['completed_at'],
      'created_at': t['created_at'],
      'updated_at': t['updated_at'],
    };

Map<String, Object?> _taskOut(UserModel m, String id) => _summary(_Names(m), m.taskView(id));

Set<String> _descendantIds(UserModel m, String id) {
  final out = <String>{};
  final queue = [id];
  while (queue.isNotEmpty) {
    final cur = queue.removeLast();
    for (final c in m.tasks(parentId: cur, includeCompleted: true)) {
      if (out.add(c['id'] as String)) queue.add(c['id'] as String);
    }
  }
  return out;
}

// ---------------------------------------------------------------------------------------------------------------------
// The tools
// ---------------------------------------------------------------------------------------------------------------------

Object? callMcpTool(UserModel m, String name, Map<String, Object?> args) {
  try {
    switch (name) {
      case 'add_task':
        final text = _text(args, 'text', required: true)!;
        final project = _project(m, _text(args, 'project'));
        final extra = {for (final k in _alertProps.keys) if (args.containsKey(k)) k: args[k]};
        final task = m.taskFromText(text, projectId: project ?? inboxId, today: _localNow(args), extra: extra);
        return {'created': _summary(_Names(m), task)};
      case 'parse_preview':
        final text = _text(args, 'text', required: true)!;
        final project = _project(m, _text(args, 'project'));
        return Map<String, Object?>.of(m.quickAddPreview(text, projectId: project ?? inboxId, today: _localNow(args)))..remove('tokens');
      case 'get_workspace_overview':
        return _overview(m, args);
      case 'list_tasks':
        return _listTasks(m, args);
      case 'get_task':
        return {'task': _getTask(m, _text(args, 'task_id', required: true, max: 100)!)};
      case 'update_task':
        final id = _text(args, 'task_id', required: true, max: 100)!;
        if (!m.taskExists(id)) throw McpToolFailure('No such task');
        m.updateTask(id, _changesFor(m, id, args));
        return {'updated': _taskOut(m, id)};
      case 'complete_task':
        final id = _text(args, 'task_id', required: true, max: 100)!;
        m.closeTask(id, withSubtasks: args['with_subtasks'] == true);
        return {'completed': _taskOut(m, id)};
      case 'reopen_task':
        final id = _text(args, 'task_id', required: true, max: 100)!;
        m.reopenTask(id);
        return {'reopened': _taskOut(m, id)};
      case 'delete_task':
        return _deleteTask(m, _text(args, 'task_id', required: true, max: 100)!, withSubtasks: _flag(args, 'with_subtasks') ?? true);
      case 'bulk_create_tasks':
        return _bulkCreateTasks(m, args);
      case 'bulk_update_tasks':
        return _bulkUpdate(m, args);
      case 'bulk_complete_tasks':
        return _bulkComplete(m, args);
      case 'bulk_delete_tasks':
        return _bulkDelete(m, args);
      case 'list_projects':
        final withArchived = _flag(args, 'include_archived') == true;
        return {
          'projects': [
            for (final p in m.projects())
              if (withArchived || p['is_archived'] != true) _projectOut(p),
          ],
        };
      case 'create_project':
        return {'created': _createProject(m, args)};
      case 'bulk_create_projects':
        return _bulkCreateProjects(m, args);
      case 'update_project':
        final id = _project(m, _text(args, 'project_id', required: true))!;
        final body = <String, Object?>{
          if (args.containsKey('name')) 'name': args['name'],
          if (_color(args) != null) 'color': _color(args),
          if (_flag(args, 'is_favorite') != null) 'is_favorite': _flag(args, 'is_favorite'),
          if (_flag(args, 'is_archived') != null) 'is_archived': _flag(args, 'is_archived'),
        };
        if (body.isEmpty) throw McpToolFailure('Nothing to change: give name, color, is_favorite or is_archived.');
        return {'updated': m.updateProject(id, body)};
      case 'delete_project':
        final id = _project(m, _text(args, 'project_id', required: true))!;
        final project = m.projectView(id);
        final alsoTasks = _flag(args, 'delete_tasks') == true;
        final affected = m.tasks(projectId: id, includeCompleted: true).length;
        m.deleteProject(id, deleteTasks: alsoTasks);
        return {
          'deleted': {'id': id, 'name': project['name']},
          'tasks_affected': affected,
          'tasks': alsoTasks ? 'The project\'s tasks were deleted too (moved to the trash).' : 'The project\'s tasks were moved to the Inbox.',
          'note': 'Moved to the trash; the apps keep it for 30 days.',
        };
      case 'list_sections':
        final project = _project(m, _text(args, 'project_id'));
        final names = _Names(m);
        return {
          'sections': [
            for (final s in m.sections(projectId: project))
              if (s['is_archived'] != true) {...s, 'project_name': names.projects[s['project_id']]},
          ],
        };
      case 'create_section':
        final project = _project(m, _text(args, 'project_id', required: true))!;
        final created = m.createSection({'project_id': project, 'name': args['name']});
        return {'created': {...created, 'project_name': _Names(m).projects[project]}};
      case 'update_section':
        final id = _sectionRef(m, args);
        final updated = m.updateSection(id, {'name': args['name']});
        return {'updated': {...updated, 'project_name': _Names(m).projects[updated['project_id']]}};
      case 'delete_section':
        final id = _sectionRef(m, args);
        final section = m.sections().firstWhere((s) => s['id'] == id);
        final affected = m.tasks(sectionId: id, includeCompleted: true).length;
        m.deleteSection(id);
        return {
          'deleted': {'id': id, 'name': section['name']},
          'tasks_affected': affected,
          'tasks': 'Its tasks stay in the project without a section.',
        };
      case 'list_labels':
        return {'labels': m.labels()};
      case 'create_label':
        return {'created': _createLabel(m, args)};
      case 'bulk_create_labels':
        return _bulkCreateLabels(m, args);
      case 'update_label':
        final id = _label(m, _text(args, 'label_id', required: true)!);
        final body = <String, Object?>{
          if (args.containsKey('name')) 'name': args['name'],
          if (_color(args) != null) 'color': _color(args),
          if (_flag(args, 'is_favorite') != null) 'is_favorite': _flag(args, 'is_favorite'),
        };
        if (body.isEmpty) throw McpToolFailure('Nothing to change: give name, color or is_favorite.');
        return {'updated': m.updateLabel(id, body)};
      case 'delete_label':
        final id = _label(m, _text(args, 'label_id', required: true)!);
        final label = m.labels().firstWhere((l) => l['id'] == id);
        final affected = m.tasks(label: label['name'] as String, includeCompleted: true).length;
        m.deleteLabel(id);
        return {'deleted': {'id': id, 'name': label['name']}, 'tasks_affected': affected};
    }
  } on ModelError catch (e) {
    throw McpToolFailure(e.message);
  }
  throw McpToolFailure('No such tool: $name');
}

String _sectionRef(UserModel m, Map<String, Object?> args) {
  final project = _project(m, _text(args, 'project_id'));
  return _section(m, _text(args, 'section_id', required: true)!, projectId: project);
}

List<String> _stringList(Object? v, String name, {int max = maxBulkTasks}) {
  if (v is! List || v.any((e) => e is! String)) throw McpToolFailure('$name must be a list of text values');
  if (v.length > max) throw McpToolFailure('$name can hold at most $max items per call; split it into smaller calls');
  return v.cast<String>();
}

List<String> _optionalList(Map<String, Object?> args, String name) => args[name] == null ? const [] : _stringList(args[name], name, max: 100);

/// Open tasks by due date and time (no date last), then priority; tasks that tie keep the order they came in.
List<Map<String, Object?>> _soonestFirst(List<Map<String, Object?>> tasks) {
  final order = {for (var i = 0; i < tasks.length; i++) tasks[i]['id'] as String: i};
  int byDue(Map<String, Object?> a, Map<String, Object?> b) {
    final da = a['due'] as Map<String, Object?>?, db = b['due'] as Map<String, Object?>?;
    var c = ((da?['date'] as String?) ?? '9999-99-99').compareTo((db?['date'] as String?) ?? '9999-99-99');
    if (c == 0) c = ((da?['time'] as String?) ?? '').compareTo((db?['time'] as String?) ?? '');
    if (c == 0) c = (a['priority'] as int).compareTo(b['priority'] as int);
    return c != 0 ? c : order[a['id']]!.compareTo(order[b['id']]!);
  }

  return [...tasks]..sort(byDue);
}

Map<String, Object?> _projectOut(Map<String, Object?> p) => {
      'id': p['id'],
      'name': p['name'],
      if (p['is_inbox'] == true) 'is_inbox': true,
      if (p['parent_id'] != null) 'parent_id': p['parent_id'],
      'color': p['color'],
      'is_favorite': p['is_favorite'],
      if (p['is_archived'] == true) 'is_archived': true,
    };

// --- the workspace at a glance -----------------------------------------------------------------------------------------

const _overviewLists = ['overdue', 'today', 'inbox'];
const _overviewListMax = 50;

Object? _overview(UserModel m, Map<String, Object?> args) {
  final include = args['include_tasks'] == null ? const <String>[] : _stringList(args['include_tasks'], 'include_tasks', max: 10);
  for (final w in include) {
    if (!_overviewLists.contains(w)) throw McpToolFailure('include_tasks can hold ${_overviewLists.join(', ')}');
  }
  final withArchived = _flag(args, 'include_archived') == true;
  final today = _todayIso(m, args);
  final open = m.tasks();
  final perProject = <String, int>{};
  final lists = {for (final w in _overviewLists) w: <Map<String, Object?>>[]};
  for (final t in open) {
    perProject.update(t['project_id'] as String, (n) => n + 1, ifAbsent: () => 1);
    final date = (t['due'] as Map<String, Object?>?)?['date'] as String?;
    if (date != null && date.compareTo(today) < 0) lists['overdue']!.add(t);
    if (date == today) lists['today']!.add(t);
    if (t['project_id'] == inboxId) lists['inbox']!.add(t);
  }
  final names = _Names(m);
  final projects = [for (final p in m.projects()) if (withArchived || p['is_archived'] != true) p];
  final shownProjects = {for (final p in projects) p['id']};
  return {
    'today': today,
    'counts': {'open': open.length, for (final w in _overviewLists) w: lists[w]!.length},
    'projects': [for (final p in projects) {..._projectOut(p), 'open_tasks': perProject[p['id']] ?? 0}],
    'sections': [
      for (final s in m.sections())
        if (s['is_archived'] != true && shownProjects.contains(s['project_id'])) {...s, 'project_name': names.projects[s['project_id']]},
    ],
    'labels': m.labels(),
    if (include.isNotEmpty)
      'tasks': {
        for (final w in include.toSet())
          w: [for (final t in _soonestFirst(lists[w]!).take(_overviewListMax)) _summary(names, t)],
      },
    if (include.any((w) => lists[w]!.length > _overviewListMax)) 'note': 'Task lists show the first $_overviewListMax; use list_tasks with when / project_id to see the rest.',
  };
}

// --- finding tasks -----------------------------------------------------------------------------------------------------

Object? _listTasks(UserModel m, Map<String, Object?> args) {
  final taskIds = args['task_ids'] == null ? null : _stringList(args['task_ids'], 'task_ids', max: maxListedTasks);
  final status = _text(args, 'status', max: 20) ?? (taskIds == null ? 'open' : 'all');
  if (!const ['open', 'completed', 'all'].contains(status)) throw McpToolFailure('status must be open, completed or all');
  final when = _text(args, 'when', max: 20);
  if (when != null && !const ['overdue', 'today', 'tomorrow', 'next_7_days', 'no_due_date'].contains(when)) {
    throw McpToolFailure('when must be overdue, today, tomorrow, next_7_days or no_due_date');
  }
  final dueDate = _isoDate(args, 'due_date');
  final after = _isoDate(args, 'due_after');
  final before = _isoDate(args, 'due_before');
  final priority = _whole(args, 'priority', min: 1, max: 4, hint: ' (1 is most urgent)');
  final recurring = _flag(args, 'has_recurrence');
  final limit = _whole(args, 'limit', min: 1, max: maxListedTasks) ?? maxListedTasks;
  final offset = _whole(args, 'offset', min: 0, max: 1000000) ?? 0;
  final words = [for (final w in (_text(args, 'query', max: 200) ?? '').toLowerCase().split(RegExp(r'\s+'))) if (w.isNotEmpty) w];

  final projectId = _project(m, _text(args, 'project_id'));
  final projectSet = <String>{
    ?projectId,
    for (final ref in _optionalList(args, 'project_ids')) _project(m, ref.trim())!,
  };
  String bare(String s) => s.trim().replaceFirst(RegExp(r'^[%@]'), '').toLowerCase();
  final wantedLabels = {
    for (final l in [?_text(args, 'label', max: 100), ..._optionalList(args, 'labels')]) bare(l),
  };
  final matchAll = _flag(args, 'match_all') == true;
  final idSet = taskIds?.toSet();
  final sectionRef = _text(args, 'section_id');
  final sectionId = sectionRef == null ? null : _section(m, sectionRef, projectId: projectId);
  final parentId = _text(args, 'parent_id', max: 100);
  if (parentId != null && !m.taskExists(parentId)) throw McpToolFailure('No such task: $parentId');

  final today = _todayIso(m, args);
  final tomorrow = _plusDays(today, 1);
  final inAWeek = _plusDays(today, 7);

  final found = <Map<String, Object?>>[];
  for (final t in m.tasks(sectionId: sectionId, parentId: parentId, includeCompleted: status != 'open', dueDate: dueDate)) {
    final done = t['is_completed'] == true;
    if (status == 'completed' && !done) continue;
    if (idSet != null && !idSet.contains(t['id'])) continue;
    if (projectSet.isNotEmpty && !projectSet.contains(t['project_id'])) continue;
    if (wantedLabels.isNotEmpty) {
      final have = {for (final l in (t['labels'] as List).cast<String>()) l.toLowerCase()};
      if (matchAll ? !wantedLabels.every(have.contains) : !wantedLabels.any(have.contains)) continue;
    }
    final due = t['due'] as Map<String, Object?>?;
    final date = due?['date'] as String?;
    if (priority != null && t['priority'] != priority) continue;
    if (recurring != null && ((due?['recurrence'] != null) != recurring)) continue;
    if (after != null && (date == null || date.compareTo(after) < 0)) continue;
    if (before != null && (date == null || date.compareTo(before) > 0)) continue;
    switch (when) {
      case 'overdue':
        if (done || date == null || date.compareTo(today) >= 0) continue;
      case 'today':
        if (date != today) continue;
      case 'tomorrow':
        if (date != tomorrow) continue;
      case 'next_7_days':
        if (date == null || date.compareTo(today) < 0 || date.compareTo(inAWeek) > 0) continue;
      case 'no_due_date':
        if (date != null) continue;
    }
    if (words.isNotEmpty) {
      final hay = '${t['title']} ${t['description']}'.toLowerCase();
      if (!words.every(hay.contains)) continue;
    }
    found.add(t);
  }

  // Open tasks soonest first (no date last), then the finished ones, newest first.
  final open = _soonestFirst([for (final t in found) if (t['is_completed'] != true) t]);
  final finished = [for (final t in found) if (t['is_completed'] == true) t]..sort((a, b) => (b['completed_at'] as String).compareTo(a['completed_at'] as String));
  final all = [...open, ...finished];
  final page = all.skip(offset).take(limit).toList();
  final names = _Names(m);
  return {
    'count': all.length,
    if (idSet != null && idSet.any((id) => !m.taskExists(id))) 'missing': [for (final id in idSet) if (!m.taskExists(id)) id],
    if (offset > 0) 'offset': offset,
    if (offset + page.length < all.length)
      'note': 'Showing ${offset + 1} to ${offset + page.length} of ${all.length}. Ask again with offset: ${offset + page.length} for the next ones, or narrow the search.',
    'tasks': [for (final t in page) _summary(names, t)],
  };
}

Map<String, Object?> _getTask(UserModel m, String id) {
  if (!m.taskExists(id)) throw McpToolFailure('No such task');
  final names = _Names(m);
  final detail = _summary(names, m.taskView(id));
  return {
    ...detail,
    'location': detail['location'], // said even when there is none
    'subtasks': [
      for (final c in m.tasks(parentId: id, includeCompleted: true))
        {'id': c['id'], 'title': c['title'], 'is_completed': c['is_completed'], 'priority': c['priority'], 'due': ?c['due']},
    ],
    'comments': [for (final c in m.comments(id)) {'id': c['id'], 'content': c['content'], 'posted_at': c['posted_at']}],
  };
}

// --- changing tasks ----------------------------------------------------------------------------------------------------

const _changeFields = [
  'title', 'description', 'priority', 'due_date', 'due_time', 'recurrence', 'deadline', 'duration_minutes', //
  'project_id', 'section_id', 'parent_id', 'labels', 'add_labels', 'remove_labels', 'location', 'alert_mode', 'speak_title',
];

/// What update_task and bulk_update_tasks ask for, turned into what [UserModel.updateTask] takes: names become ids and
/// add/remove of labels become the full list.
Map<String, Object?> _changesFor(UserModel m, String taskId, Map<String, Object?> args) {
  final given = [for (final k in _changeFields) if (args.containsKey(k)) k];
  if (given.isEmpty) throw McpToolFailure('Nothing to change: give at least one of ${_changeFields.join(', ')}.');
  final task = m.taskView(taskId);
  final body = <String, Object?>{};

  String? newProject;
  if (args.containsKey('project_id')) {
    // null means the Inbox, the same as the name "Inbox".
    newProject = args['project_id'] == null ? inboxId : _project(m, _asText(args['project_id'], 'project_id', max: 200).trim());
    body['project_id'] = newProject;
  }
  for (final k in given) {
    final v = args[k];
    switch (k) {
      case 'title' || 'description':
        body[k] = _asText(v, k, max: k == 'title' ? 500 : 20000);
      case 'priority':
        if (v == null) throw McpToolFailure('priority cannot be empty');
        body[k] = _whole(args, 'priority', min: 1, max: 4, hint: ' (1 is most urgent)');
      case 'due_date' || 'due_time' || 'recurrence' || 'deadline':
        body[k] = v == null ? null : _asText(v, k, max: 200).trim();
      case 'duration_minutes':
        body[k] = v == null ? null : _whole(args, k, min: 1, max: 14400);
      case 'section_id':
        body[k] = v == null ? null : _section(m, _asText(v, k, max: 200).trim(), projectId: newProject ?? task['project_id'] as String?);
      case 'parent_id':
        body[k] = v == null ? null : _asText(v, k, max: 100).trim();
      case 'location' || 'alert_mode' || 'speak_title':
        body[k] = v; // checked by the model
    }
  }
  if (args.containsKey('labels') || args.containsKey('add_labels') || args.containsKey('remove_labels')) {
    String bare(String s) => s.trim().replaceFirst(RegExp(r'^[%@]'), '');
    final names = [if (args.containsKey('labels')) ..._names(args['labels'], 'labels') else ...(task['labels'] as List).cast<String>()];
    for (final a in args.containsKey('add_labels') ? _names(args['add_labels'], 'add_labels') : const <String>[]) {
      if (!names.any((n) => bare(n).toLowerCase() == bare(a).toLowerCase())) names.add(a);
    }
    for (final r in args.containsKey('remove_labels') ? _names(args['remove_labels'], 'remove_labels') : const <String>[]) {
      names.removeWhere((n) => bare(n).toLowerCase() == bare(r).toLowerCase());
    }
    body['labels'] = names;
  }
  return body;
}

Object? _deleteTask(UserModel m, String id, {required bool withSubtasks}) {
  if (!m.taskExists(id)) throw McpToolFailure('No such task');
  final t = m.taskView(id);
  var subtasks = _descendantIds(m, id).length;
  if (!withSubtasks) {
    for (final c in m.tasks(parentId: id, includeCompleted: true)) {
      m.updateTask(c['id'] as String, {'parent_id': t['parent_id']});
    }
    subtasks = 0;
  }
  m.deleteTask(id);
  return {
    'deleted': {'id': id, 'title': t['title']},
    'subtasks_deleted': subtasks,
    'note': 'Moved to the trash; the apps keep it for 30 days.',
  };
}

List<String> _taskIds(UserModel m, Map<String, Object?> args) {
  final raw = args['task_ids'];
  if (raw is! List || raw.isEmpty || raw.any((e) => e is! String)) throw McpToolFailure('task_ids must list at least one task id');
  if (raw.length > maxBulkTasks) throw McpToolFailure('task_ids can hold at most $maxBulkTasks tasks per call; split it into smaller calls');
  return raw.cast<String>().toSet().toList();
}

void _mustExist(UserModel m, List<String> ids) {
  final missing = [for (final id in ids) if (!m.taskExists(id)) id];
  if (missing.isNotEmpty) throw McpToolFailure('These tasks do not exist: ${missing.join(', ')}. Nothing was changed.');
}

/// Runs [work] in one all-or-nothing step: if it throws, whatever it wrote is undone (and the webhooks it would have
/// fired are dropped) and the model re-reads the store.
T _atomic<T>(UserModel m, T Function() work) {
  try {
    return m.store.batch(work);
  } catch (_) {
    m.reload();
    rethrow;
  }
}

/// Does [work] for each of [count] items and answers `{doneKey: [...], failed: [...]}`. [who] names item i for a
/// message. With [atomic] the first failure undoes everything and is raised; otherwise each item stands alone (a failed
/// item leaves no half-written change) and failures are listed so the assistant knows what worked.
Map<String, Object?> _runBatch(
  UserModel m,
  String doneKey,
  int count,
  bool atomic,
  Map<String, Object?> Function(int i) work,
  Map<String, Object?> Function(int i) who,
) {
  final done = <Map<String, Object?>>[];
  final failed = <Map<String, Object?>>[];
  String? reason(Object e) => e is McpToolFailure ? e.message : (e is ModelError ? e.message : null);

  if (atomic) {
    _atomic(m, () {
      for (var i = 0; i < count; i++) {
        try {
          done.add(work(i));
        } catch (e) {
          final why = reason(e);
          if (why == null) rethrow;
          throw McpToolFailure('${jsonEncode(who(i))} failed: $why Nothing was saved.');
        }
      }
    });
  } else {
    for (var i = 0; i < count; i++) {
      try {
        done.add(_atomic(m, () => work(i)));
      } catch (e) {
        final why = reason(e);
        if (why == null) rethrow;
        failed.add({...who(i), 'error': why});
      }
    }
  }
  if (done.isEmpty && failed.isNotEmpty) throw McpToolFailure('Nothing was saved. ${failed.first['error']}');
  return {doneKey: done, 'failed': failed};
}

List<Map<String, Object?>> _items(Object? raw, String name, String plainKey) {
  if (raw is! List || raw.isEmpty) throw McpToolFailure('$name must list at least one item');
  if (raw.length > maxBulkTasks) throw McpToolFailure('$name can hold at most $maxBulkTasks items per call; split it into smaller calls');
  return [
    for (final e in raw)
      if (e is String)
        {plainKey: e}
      else if (e is Map)
        e.cast<String, Object?>()
      else
        throw McpToolFailure('Each item in $name must be an object (or a plain text)'),
  ];
}

Object? _bulkCreateTasks(UserModel m, Map<String, Object?> args) {
  final items = _items(args['tasks'], 'tasks', 'text');
  final fallbackProject = _text(args, 'project');
  final today = _localNow(args);
  return _runBatch(m, 'created', items.length, _flag(args, 'atomic') == true, (i) {
    final item = items[i];
    final project = _project(m, _text(item, 'project') ?? fallbackProject);
    final task = m.taskFromText(_text(item, 'text', required: true)!, projectId: project ?? inboxId, today: today);
    final id = task['id'] as String;
    final extra = {for (final k in _changeFields) if (k != 'project_id' && k != 'parent_id' && item.containsKey(k)) k: item[k]};
    if (extra.isEmpty) return _summary(_Names(m), task);
    m.updateTask(id, _changesFor(m, id, extra));
    return _taskOut(m, id);
  }, (i) => {'item': i + 1, 'text': items[i]['text']});
}

Object? _bulkUpdate(UserModel m, Map<String, Object?> args) {
  final jobs = <({String id, Map<String, Object?> change})>[];
  if (args['items'] != null) {
    if (args.containsKey('task_ids') || args.containsKey('changes')) throw McpToolFailure('Give either items, or task_ids with changes, not both');
    final raw = args['items'];
    if (raw is! List || raw.isEmpty) throw McpToolFailure('items must list at least one {task_id, changes}');
    if (raw.length > maxBulkTasks) throw McpToolFailure('items can hold at most $maxBulkTasks tasks per call; split it into smaller calls');
    for (final e in raw) {
      if (e is! Map || e['task_id'] is! String || e['changes'] is! Map || (e['changes'] as Map).isEmpty) {
        throw McpToolFailure('Each item needs a task_id and the changes for it, like {"task_id": "...", "changes": {"priority": 1}}');
      }
      jobs.add((id: e['task_id'] as String, change: (e['changes'] as Map).cast<String, Object?>()));
    }
  } else {
    final ids = _taskIds(m, args);
    final changes = args['changes'];
    if (changes is! Map || changes.isEmpty) throw McpToolFailure('changes must say what to change, like {"priority": 1}');
    for (final id in ids) {
      jobs.add((id: id, change: changes.cast<String, Object?>()));
    }
  }
  _mustExist(m, [for (final j in jobs) j.id]);
  return _runBatch(m, 'updated', jobs.length, _flag(args, 'atomic') == true, (i) {
    final job = jobs[i];
    m.updateTask(job.id, _changesFor(m, job.id, job.change));
    return _taskOut(m, job.id);
  }, (i) => {'task_id': jobs[i].id});
}

Object? _bulkComplete(UserModel m, Map<String, Object?> args) {
  final ids = _taskIds(m, args);
  _mustExist(m, ids);
  final completing = _flag(args, 'completed') ?? true;
  final withSubtasks = _flag(args, 'with_subtasks') == true;
  return _runBatch(m, completing ? 'completed' : 'reopened', ids.length, _flag(args, 'atomic') == true, (i) {
    if (completing) {
      m.closeTask(ids[i], withSubtasks: withSubtasks);
    } else {
      m.reopenTask(ids[i]);
    }
    return _taskOut(m, ids[i]);
  }, (i) => {'task_id': ids[i]});
}

Map<String, Object?> _createProject(UserModel m, Map<String, Object?> args) {
  final parent = _project(m, _text(args, 'parent_id'));
  return m.createProject({
    'name': args['name'],
    'parent_id': ?parent,
    if (_color(args) != null) 'color': _color(args),
    if (_flag(args, 'is_favorite') != null) 'is_favorite': _flag(args, 'is_favorite'),
  });
}

Map<String, Object?> _createLabel(UserModel m, Map<String, Object?> args) {
  var label = m.createLabel({'name': args['name']});
  final color = _color(args);
  if (color != null) label = m.updateLabel(label['id'] as String, {'color': color});
  return label;
}

Object? _bulkCreateProjects(UserModel m, Map<String, Object?> args) {
  final items = _items(args['projects'], 'projects', 'name');
  return _runBatch(m, 'created', items.length, _flag(args, 'atomic') == true, (i) => _createProject(m, items[i]), (i) => {'item': i + 1, 'name': items[i]['name']});
}

Object? _bulkCreateLabels(UserModel m, Map<String, Object?> args) {
  final items = _items(args['labels'], 'labels', 'name');
  return _runBatch(m, 'created', items.length, _flag(args, 'atomic') == true, (i) => _createLabel(m, items[i]), (i) => {'item': i + 1, 'name': items[i]['name']});
}

Object? _bulkDelete(UserModel m, Map<String, Object?> args) {
  final ids = _taskIds(m, args);
  _mustExist(m, ids);
  final deleted = <Map<String, Object?>>[];
  var subtasks = 0;
  for (final id in ids) {
    if (!m.taskExists(id)) continue; // already went with a parent named in the same call
    final t = m.taskView(id);
    subtasks += _descendantIds(m, id).length;
    m.deleteTask(id);
    deleted.add({'id': id, 'title': t['title']});
  }
  return {'deleted': deleted, 'subtasks_deleted': subtasks, 'note': 'Moved to the trash; the apps keep them for 30 days.'};
}
