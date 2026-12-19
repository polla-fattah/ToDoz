/// The tools an AI assistant gets from the ToDoz server (see mcp.dart for the protocol around them): add, find, read,
/// change, reopen and delete tasks, and manage projects, sections and labels. Every tool works on one person's data
/// through [UserModel], the same code the REST API uses, so what an assistant does shows in the apps at their next sync.
library;

import 'package:taskflow_core/date_parser.dart';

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

/// The fields update_task and bulk_update_tasks can change. `null` clears a date, time, repeat, deadline, duration,
/// section or parent.
final Map<String, Object?> _changeProps = {
  'title': _str('New title.'),
  'description': _str('New notes (replaces the old; an empty text clears them).'),
  'priority': _int('1 (most urgent) to 4 (none).'),
  'due_date': _nullableStr('Due date as YYYY-MM-DD, or null to clear the date (this also clears the time and repeat).'),
  'due_time': _nullableStr('Due time as HH:MM (24 hours), or null for a task without a time. The task needs a due date.'),
  'recurrence': _nullableStr('A repeat such as "every monday" or "every 2 weeks", or null to stop repeating. The task needs a due date.'),
  'deadline': _nullableStr('A hard deadline as YYYY-MM-DD, or null to clear it.'),
  'duration_minutes': {'type': ['integer', 'null'], 'description': 'How long it takes in minutes (1 to 14400), or null.'},
  'project_id': _str('Move to this project (name or id; "Inbox" for the Inbox). Subtasks move with the task.'),
  'section_id': _nullableStr('Put in this section (name or id, looked up in the task\'s project), or null for none.'),
  'parent_id': _nullableStr('Make it a subtask of this task (id), or null to make it a top-level task again.'),
  'labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The full list of label names the task should have (replaces the current ones).'},
  'add_labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Label names to add, keeping the others.'},
  'remove_labels': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Label names to take off, keeping the others.'},
};

final mcpTools = <McpTool>[
  McpTool(
    'add_task',
    'Add a task',
    'Add a task to ToDoz from a Quick Add line. The line is understood the way the ToDoz apps understand it: dates and times '
        '("tomorrow 5pm", "every monday"), priority (p1 is most urgent, p4 least), #Project, %label, and /Section. '
        'Example: "Submit revisions tomorrow 4pm p1 #Research %writing". Returns the task that was created.',
    {
      'text': _str('The Quick Add line, e.g. "Buy milk tomorrow 5pm p2 #Home".'),
      'project': _projectProp,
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
    'list_tasks',
    'Find tasks',
    'List or search tasks. By default only open tasks, soonest due first (tasks without a date last). Combine any filters: '
        'status ("open", "completed" or "all", to check what is already done), query (words in the title or notes), when '
        '(overdue, today, tomorrow, next_7_days, no_due_date), due_date, due_after and due_before (both inclusive), '
        'priority, project_id, section_id, parent_id (the subtasks of a task), label, has_recurrence. '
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
        'subtasks, comments, timestamps and whether it is done.',
    {'task_id': _taskIdProp},
    required: ['task_id'],
  ),
  McpTool(
    'update_task',
    'Change a task',
    'Edit any field of an existing task: title, notes, due date and time, repeat, priority, project, section, parent '
        '(make it a subtask, or a top-level task again) and labels. Only the fields you give change. Pass null to clear a '
        'date, time, repeat, deadline, section or parent. Projects, sections and labels can be given by name.',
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
    'bulk_update_tasks',
    'Change several tasks',
    'Apply the same change to up to $maxBulkTasks tasks in one call (for example move them, set a priority, add a label '
        'or push the date). "changes" takes the same fields as update_task. If any id does not exist nothing is changed; '
        'a task that cannot take the change is listed under "failed" and the others are still updated.',
    {
      'task_ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The task ids, at most $maxBulkTasks.'},
      'changes': {'type': 'object', 'properties': _changeProps, 'description': 'The fields to change, as in update_task.'},
    },
    required: ['task_ids', 'changes'],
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
        final task = m.taskFromText(text, projectId: project ?? inboxId, today: _localNow(args));
        return {'created': _summary(_Names(m), task)};
      case 'parse_preview':
        final text = _text(args, 'text', required: true)!;
        final project = _project(m, _text(args, 'project'));
        return Map<String, Object?>.of(m.quickAddPreview(text, projectId: project ?? inboxId, today: _localNow(args)))..remove('tokens');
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
      case 'bulk_update_tasks':
        return _bulkUpdate(m, args);
      case 'bulk_delete_tasks':
        return _bulkDelete(m, args);
      case 'list_projects':
        final withArchived = _flag(args, 'include_archived') == true;
        return {
          'projects': [
            for (final p in m.projects())
              if (withArchived || p['is_archived'] != true)
                {
                  'id': p['id'],
                  'name': p['name'],
                  if (p['is_inbox'] == true) 'is_inbox': true,
                  if (p['parent_id'] != null) 'parent_id': p['parent_id'],
                  'color': p['color'],
                  'is_favorite': p['is_favorite'],
                  if (p['is_archived'] == true) 'is_archived': true,
                },
          ],
        };
      case 'create_project':
        final parent = _project(m, _text(args, 'parent_id'));
        final created = m.createProject({
          'name': args['name'],
          'parent_id': ?parent,
          if (_color(args) != null) 'color': _color(args),
          if (_flag(args, 'is_favorite') != null) 'is_favorite': _flag(args, 'is_favorite'),
        });
        return {'created': created};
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
        var label = m.createLabel({'name': args['name']});
        final color = _color(args);
        if (color != null) label = m.updateLabel(label['id'] as String, {'color': color});
        return {'created': label};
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

// --- finding tasks -----------------------------------------------------------------------------------------------------

Object? _listTasks(UserModel m, Map<String, Object?> args) {
  final status = _text(args, 'status', max: 20) ?? 'open';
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
  final sectionRef = _text(args, 'section_id');
  final sectionId = sectionRef == null ? null : _section(m, sectionRef, projectId: projectId);
  final parentId = _text(args, 'parent_id', max: 100);
  if (parentId != null && !m.taskExists(parentId)) throw McpToolFailure('No such task: $parentId');

  final today = _todayIso(m, args);
  final tomorrow = _plusDays(today, 1);
  final inAWeek = _plusDays(today, 7);

  final found = <Map<String, Object?>>[];
  for (final t in m.tasks(projectId: projectId, sectionId: sectionId, parentId: parentId, label: _text(args, 'label', max: 100), includeCompleted: status != 'open', dueDate: dueDate)) {
    final done = t['is_completed'] == true;
    if (status == 'completed' && !done) continue;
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

  // Open tasks soonest first (no date last), then the finished ones, newest first. The sort is stable.
  final order = {for (var i = 0; i < found.length; i++) found[i]['id'] as String: i};
  int byDue(Map<String, Object?> a, Map<String, Object?> b) {
    final da = a['due'] as Map<String, Object?>?, db = b['due'] as Map<String, Object?>?;
    var c = ((da?['date'] as String?) ?? '9999-99-99').compareTo((db?['date'] as String?) ?? '9999-99-99');
    if (c == 0) c = ((da?['time'] as String?) ?? '').compareTo((db?['time'] as String?) ?? '');
    if (c == 0) c = (a['priority'] as int).compareTo(b['priority'] as int);
    return c != 0 ? c : order[a['id']]!.compareTo(order[b['id']]!);
  }

  final open = [for (final t in found) if (t['is_completed'] != true) t]..sort(byDue);
  final finished = [for (final t in found) if (t['is_completed'] == true) t]..sort((a, b) => (b['completed_at'] as String).compareTo(a['completed_at'] as String));
  final all = [...open, ...finished];
  final page = all.skip(offset).take(limit).toList();
  final names = _Names(m);
  return {
    'count': all.length,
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
  'project_id', 'section_id', 'parent_id', 'labels', 'add_labels', 'remove_labels',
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
    if (args['project_id'] == null) throw McpToolFailure('project_id cannot be empty: use "Inbox" for the Inbox');
    newProject = _project(m, _asText(args['project_id'], 'project_id', max: 200).trim());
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

Object? _bulkUpdate(UserModel m, Map<String, Object?> args) {
  final ids = _taskIds(m, args);
  final changes = args['changes'];
  if (changes is! Map || changes.isEmpty) throw McpToolFailure('changes must say what to change, like {"priority": 1}');
  final change = changes.cast<String, Object?>();
  _mustExist(m, ids);
  final updated = <Map<String, Object?>>[];
  final failed = <Map<String, Object?>>[];
  for (final id in ids) {
    try {
      m.updateTask(id, _changesFor(m, id, change));
      updated.add(_taskOut(m, id));
    } on McpToolFailure catch (e) {
      failed.add({'task_id': id, 'error': e.message});
    } on ModelError catch (e) {
      failed.add({'task_id': id, 'error': e.message});
    }
  }
  if (updated.isEmpty) throw McpToolFailure('No task was changed. ${failed.first['error']}');
  return {'updated': updated, 'failed': failed};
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
