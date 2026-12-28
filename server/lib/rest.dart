/// The REST API for the owner's own scripts (FR-I4): `/api/v1/...`, with a
/// personal API token. It reads and writes the same data the apps sync, so
/// whatever a script does appears on every device at its next sync.
library;

import 'dart:async';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:taskflow_core/date_parser.dart' show parseIsoDate;

import 'model.dart';
import 'store.dart';

/// What the REST routes need from the surrounding server.
class RestContext {
  RestContext({
    required this.store,
    required this.readJson,
    required this.json,
    required this.error,
    required this.authenticate,
    this.onEdited,
    this.fileSize,
  });

  final Store store;
  final Future<Object?> Function(Request) readJson;
  final Response Function(int status, Object? body) json;
  final Response Function(int status, String code, String message) error;

  /// Checks the API token and the rate limit; throws a [Response] ... see [RestAuth].
  final RestAuth Function(Request) authenticate;

  /// Called after a script changed data (the webhook sender hooks in here).
  final void Function(String userId, List<FieldEdit> edits)? onEdited;

  /// The size of a file this person uploaded, or null if they have none with that hash.
  final int? Function(String userId, String hash)? fileSize;
}

class RestAuth {
  RestAuth(this.userId, this.tokenId, this.readOnly);
  final String userId;
  final String tokenId;
  final bool readOnly;
}

/// Thrown by [RestContext.authenticate] to answer with an error.
class RestRefusal implements Exception {
  RestRefusal(this.status, this.code, this.message, {this.headers = const {}});
  final int status;
  final String code;
  final String message;
  final Map<String, String> headers;
}

/// The sender's own date and time, like `2026-10-19T14:30`, or null if they sent none.
DateTime? _localTime(Object? v) {
  if (v == null) return null;
  final t = v is String ? DateTime.tryParse(v) : null;
  if (t == null) throw ModelError(400, 'today must be a local date and time like 2026-10-19T14:30');
  return DateTime(t.year, t.month, t.day, t.hour, t.minute);
}

void registerRest(Router router, RestContext c) {
  Future<Response> run(Request r, {required bool write, required FutureOr<Object?> Function(UserModel m, Map<String, Object?> body) f, int okStatus = 200}) async {
    try {
      final auth = c.authenticate(r);
      if (write && auth.readOnly) return c.error(403, 'read_only', 'This token can only read');
      Map<String, Object?> body = const {};
      if (r.method == 'POST' || r.method == 'PUT') {
        final hasBody = (r.contentLength ?? 0) > 0 || r.headers['transfer-encoding'] != null;
        if (hasBody) {
          final parsed = await c.readJson(r);
          if (parsed is! Map) return c.error(400, 'bad_request', 'Send a JSON object');
          body = parsed.cast<String, Object?>();
        }
      }
      final model = UserModel(c.store, auth.userId, source: 'api:${auth.tokenId}', enforceRoles: true);
      final result = await f(model, body);
      if (result == null) return Response(204);
      return c.json(okStatus, result);
    } on RestRefusal catch (e) {
      return c.error(e.status, e.code, e.message).change(headers: e.headers);
    } on ModelError catch (e) {
      return c.error(e.status, e.status == 404 ? 'not_found' : (e.status == 403 ? 'forbidden' : 'bad_request'), e.message);
    }
  }

  String? q(Request r, String name) {
    final v = r.url.queryParameters[name];
    return v == null || v.isEmpty ? null : v;
  }

  // --- tasks ---------------------------------------------------------------------

  router.get('/api/v1/tasks', (Request r) => run(r, write: false, f: (m, _) => {
        'tasks': m.tasks(
          projectId: q(r, 'project_id'),
          sectionId: q(r, 'section_id'),
          parentId: q(r, 'parent_id'),
          label: q(r, 'label'),
          dueDate: q(r, 'due_date'),
          includeCompleted: q(r, 'include_completed') == 'true',
        ),
      }));

  router.post('/api/v1/tasks', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createTask(b)));

  /// The later days of repeating tasks in a range, for the calendar: `from` and `to` (dates), and optionally `today`
  /// (the caller's date; days up to it are left out). Must be registered before the `<id>` route below.
  router.get('/api/v1/tasks/occurrences', (Request r) => run(r, write: false, f: (m, _) {
        final from = q(r, 'from'), to = q(r, 'to');
        if (from == null || to == null) throw ModelError(400, 'Send from and to, like ?from=2026-10-19&to=2026-10-25');
        final today = q(r, 'today') == null ? DateTime.now() : parseIsoDate(q(r, 'today')!);
        if (today == null) throw ModelError(400, 'today must be a date like 2026-10-19');
        return {'occurrences': m.repeatOccurrences(from: from, to: to, today: today)};
      }));

  router.get('/api/v1/tasks/<id>', (Request r, String id) => run(r, write: false, f: (m, _) {
        if (!m.taskExists(id)) throw ModelError(404, 'No such task');
        return m.taskView(id);
      }));

  /// Puts tasks in the order given (drag and drop). Must be registered before the `<id>` route below.
  router.post('/api/v1/tasks/reorder', (Request r) => run(r, write: true, f: (m, b) {
        m.reorderTasks(b['ids']);
        return null;
      }));

  router.post('/api/v1/tasks/<id>', (Request r, String id) => run(r, write: true, f: (m, b) => m.updateTask(id, b)));

  router.delete('/api/v1/tasks/<id>', (Request r, String id) => run(r, write: true, f: (m, _) {
        m.deleteTask(id);
        return null;
      }));

  router.post('/api/v1/tasks/<id>/close', (Request r, String id) => run(r, write: true, f: (m, b) => m.closeTask(id, withSubtasks: b['with_subtasks'] == true)));

  router.post('/api/v1/tasks/<id>/reopen', (Request r, String id) => run(r, write: true, f: (m, _) => m.reopenTask(id)));

  /// Makes a task from a Quick Add line, the way the apps do (`Buy milk tomorrow 5pm p1 #Home %errands`).
  /// Body: `text`, optionally `project_id` (used when the line names no project) and `today`, the sender's local
  /// date and time like `2026-10-19T14:30` (so "tomorrow" means the sender's tomorrow), and `location`, `alert_mode` and
  /// `speak_title` as for a new task.
  router.post('/api/v1/quick-add', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) {
        final text = b['text'];
        if (text is! String || text.trim().isEmpty) throw ModelError(400, 'Send {"text": "Buy milk tomorrow p1"}');
        if (text.length > 2000) throw ModelError(400, 'The text is too long');
        final project = b['project_id'];
        if (project != null && project is! String) throw ModelError(400, 'project_id must be text');
        final today = _localTime(b['today']);
        if (project != null && !m.projectExists(project as String)) throw ModelError(404, 'The project does not exist');
        final extra = {for (final k in const ['location', 'alert_mode', 'speak_title']) if (b[k] != null) k: b[k]};
        return m.taskFromText(text, projectId: (project as String?) ?? inboxId, today: today, extra: extra);
      }));

  /// What a Quick Add line means, without saving it (the web client's live preview). Same body as quick-add.
  router.post('/api/v1/quick-add/parse', (Request r) => run(r, write: false, f: (m, b) {
        final text = b['text'];
        if (text is! String) throw ModelError(400, 'Send {"text": "..."}');
        if (text.length > 2000) throw ModelError(400, 'The text is too long');
        final today = _localTime(b['today']);
        final project = b['project_id'];
        if (project != null && (project is! String || !m.projectExists(project))) throw ModelError(404, 'The project does not exist');
        return m.quickAddPreview(text, projectId: (project as String?) ?? inboxId, today: today);
      }));

  /// Signs out: the token used for this call stops working (the web client's "Sign out").
  router.delete('/api/v1/session', (Request r) async {
    try {
      final auth = c.authenticate(r);
      c.store.revokeApiToken(auth.userId, auth.tokenId);
      return Response(204);
    } on RestRefusal catch (e) {
      return c.error(e.status, e.code, e.message).change(headers: e.headers);
    }
  });

  // --- projects, sections, labels ----------------------------------------------------

  router.get('/api/v1/projects', (Request r) => run(r, write: false, f: (m, _) => {'projects': m.projects()}));
  router.post('/api/v1/projects', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createProject(b)));
  router.get('/api/v1/projects/<id>', (Request r, String id) => run(r, write: false, f: (m, _) {
        if (!m.projectExists(id)) throw ModelError(404, 'No such project');
        return m.projectView(id);
      }));
  router.post('/api/v1/projects/<id>', (Request r, String id) => run(r, write: true, f: (m, b) => m.updateProject(id, b)));
  router.delete('/api/v1/projects/<id>', (Request r, String id) => run(r, write: true, f: (m, _) {
        m.deleteProject(id, deleteTasks: q(r, 'delete_tasks') == 'true');
        return null;
      }));

  router.get('/api/v1/sections', (Request r) => run(r, write: false, f: (m, _) => {'sections': m.sections(projectId: q(r, 'project_id'))}));
  router.post('/api/v1/sections', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createSection(b)));
  router.post('/api/v1/sections/reorder', (Request r) => run(r, write: true, f: (m, b) {
        m.reorderSections(b['ids']);
        return null;
      }));
  router.post('/api/v1/sections/<id>', (Request r, String id) => run(r, write: true, f: (m, b) => m.updateSection(id, b)));
  router.delete('/api/v1/sections/<id>', (Request r, String id) => run(r, write: true, f: (m, _) {
        m.deleteSection(id);
        return null;
      }));

  router.get('/api/v1/labels', (Request r) => run(r, write: false, f: (m, _) => {'labels': m.labels()}));
  router.post('/api/v1/labels', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createLabel(b)));
  router.delete('/api/v1/labels/<id>', (Request r, String id) => run(r, write: true, f: (m, _) {
        m.deleteLabel(id);
        return null;
      }));

  // --- comments, filters, reminders, completed items ------------------------------------

  router.get('/api/v1/comments', (Request r) => run(r, write: false, f: (m, _) {
        final task = q(r, 'task_id');
        if (task == null) throw ModelError(400, 'Give task_id');
        if (!m.taskExists(task)) throw ModelError(404, 'No such task');
        return {'comments': m.comments(task)};
      }));
  router.post('/api/v1/comments', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createComment(b, hasFile: (hash) => c.fileSize?.call(m.userId, hash))));
  router.delete('/api/v1/comments/<id>', (Request r, String id) => run(r, write: true, f: (m, _) {
        m.deleteComment(id);
        return null;
      }));

  router.get('/api/v1/filters', (Request r) => run(r, write: false, f: (m, _) => {'filters': m.filters()}));
  router.post('/api/v1/filters', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createFilter(b)));

  /// The open tasks that fit a query (saved or not yet). Body: `query`, optionally `today`, the sender's local date and
  /// time like `2026-10-19T14:30`, and `week_start` (1 = Monday). Must be registered before the `<id>` route below.
  router.post('/api/v1/filters/run', (Request r) => run(r, write: false, f: (m, b) {
        final query = b['query'], week = b['week_start'] ?? 1;
        if (query is! String || query.length > 2000) throw ModelError(400, 'Send {"query": "today | overdue"}');
        if (week is! int || week < 1 || week > 7) throw ModelError(400, 'week_start must be 1 (Monday) to 7');
        return m.runFilter(query, today: _localTime(b['today']), weekStart: week);
      }));

  router.post('/api/v1/filters/<id>', (Request r, String id) => run(r, write: true, f: (m, b) => m.updateFilter(id, b)));
  router.delete('/api/v1/filters/<id>', (Request r, String id) => run(r, write: true, f: (m, _) {
        m.deleteFilter(id);
        return null;
      }));

  router.get('/api/v1/reminders', (Request r) => run(r, write: false, f: (m, _) {
        final task = q(r, 'task_id');
        if (task == null) throw ModelError(400, 'Give task_id');
        if (!m.taskExists(task)) throw ModelError(404, 'No such task');
        return {'reminders': m.reminders(task)};
      }));

  router.get('/api/v1/places', (Request r) => run(r, write: false, f: (m, _) => {'places': m.places()}));

  /// Saves a place for reminders: `name`, and `lat` with `lng` or a full Google Maps link as `url`. One that is saved
  /// already comes back as it is.
  router.post('/api/v1/places', (Request r) => run(r, write: true, okStatus: 201, f: (m, b) => m.createPlace(b)));

  router.get('/api/v1/completed', (Request r) => run(r, write: false, f: (m, _) {
        DateTime? date(String name) {
          final v = q(r, name);
          if (v == null) return null;
          final d = DateTime.tryParse(v);
          if (d == null) throw ModelError(400, '$name must be an ISO date or time');
          return d.isUtc ? d : DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second);
        }

        final limit = (int.tryParse(q(r, 'limit') ?? '') ?? 200).clamp(1, 1000);
        return {'items': m.completed(since: date('since'), until: date('until'), limit: limit)};
      }));
}
