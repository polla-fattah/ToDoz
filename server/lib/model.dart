/// A person's tasks, projects and the rest, read from the synced fields and
/// changed by writing fields back (REST API, webhooks, calendar link).
///
/// The app's database is the model; the server only stores its fields. This
/// file knows how those fields spell a task (dates as `YYYY-MM-DD`, times in
/// whole seconds since 1970, labels as `task|label` link rows) so outside
/// callers can work with plain objects.
library;

import 'dart:convert';
import 'dart:math';

import 'package:taskflow_core/date_parser.dart';
import 'package:taskflow_core/filter.dart';
import 'package:taskflow_core/location.dart';
import 'package:taskflow_core/quick_add.dart';
import 'package:taskflow_core/recurrence.dart';
import 'package:taskflow_core/reminder.dart';
import 'package:taskflow_core/sharing.dart';
import 'package:taskflow_core/sync.dart';
import 'package:taskflow_core/view_options.dart';

import 'blobs.dart' show isBlobHash;
import 'store.dart';

/// A request the person made that cannot be done; [message] says why.
class ModelError implements Exception {
  ModelError(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

const inboxId = 'inbox';
const maxTaskDepth = 4;
const maxProjectDepth = 3;

typedef Rows = Map<String, Map<String, Object?>>;

String _iso(Object? seconds) => seconds is int ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true).toIso8601String() : '';

/// A read-only view of one person's data at one moment, with the writes that
/// keep it consistent.
class UserModel {
  UserModel(this.store, this.userId, {this.source = 'api', this.enforceRoles = false}) : _data = store.snapshot(userId);

  final Store store;
  final String userId;
  final String source;

  /// Refuse, with a reason, what this person's role in a shared project does not let them write. Without it such a
  /// write is quietly undone, as it is for a phone that synced one.
  final bool enforceRoles;
  Map<String, Rows> _data;

  Rows table(String name) => _data.putIfAbsent(name, () => {});

  void reload() {
    _data = store.snapshot(userId);
    _placesOf = null;
    _remindersOf = null;
  }

  DateTime get now => store.now;
  int get _nowSec => now.millisecondsSinceEpoch ~/ 1000;

  /// Every write goes through here.
  void _save(List<FieldEdit> edits) {
    if (enforceRoles) _checkRoles(edits);
    store.applyEdits(userId, source, edits);
  }

  void _checkRoles(List<FieldEdit> edits) {
    final roles = store.shares.rolesOf(userId);
    if (roles.isEmpty) return;
    Object? written(String table, String row, String col) => edits.where((e) => e.table == table && e.row == row && e.col == col).firstOrNull?.value;
    Object? now(String table, String? row, String col) => row == null ? null : _data[table]?[row]?[col] ?? written(table, row, col);
    for (final e in edits) {
      if (!sharedTables.contains(e.table) || e.col == 'updated_at') continue;
      final task = switch (e.table) {
        'comments' => now('comments', e.row, 'task_id') as String?,
        'attachments' => now('comments', now('attachments', e.row, 'comment_id') as String?, 'task_id') as String?,
        _ => null,
      };
      final projects = switch (e.table) {
        'projects' => [e.row],
        'sections' || 'tasks' => [now(e.table, e.row, 'project_id'), written(e.table, e.row, 'project_id')],
        _ => [now('tasks', task, 'project_id')],
      };
      for (final p in projects) {
        final role = roles[p];
        if (role == null || mayWrite(role, e.table, e.col)) continue;
        throw ModelError(403, role == ShareRole.viewer ? 'You can only look at this shared project' : 'Only an owner or admin can change a shared project and its sections');
      }
    }
  }

  static final _rand = Random.secure();

  static String newId() {
    String h(int n) => n.toRadixString(16).padLeft(2, '0');
    final b = List<int>.generate(16, (_) => _rand.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final s = b.map(h).join();
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
  }

  bool _live(Map<String, Object?>? r) => r != null && r['deleted_at'] == null;

  // ---------------------------------------------------------------------------
  // Reading
  // ---------------------------------------------------------------------------

  Map<String, Object?>? _row(String table, String id) => this.table(table)[id];

  List<String> labelNamesOf(String taskId) {
    final out = <String>[];
    for (final key in table('task_labels').keys) {
      if (key.startsWith('$taskId|')) {
        final l = _row('labels', key.substring(taskId.length + 1));
        if (_live(l)) out.add(l!['name'] as String);
      }
    }
    return out..sort();
  }

  /// The live location reminders of every task, oldest first, looked up once until the data changes.
  Map<String, List<({String id, String placeId, LocationTrigger trigger})>>? _placesOf;

  List<({String id, String placeId, LocationTrigger trigger})> _locationReminders(String taskId) {
    var all = _placesOf;
    if (all == null) {
      final rows = [
        for (final e in table('location_reminders').entries)
          if (_live(e.value) && e.value['task_id'] is String && _live(_row('places', '${e.value['place_id']}'))) e,
      ]..sort((a, b) {
          final c = ((a.value['created_at'] as int?) ?? 0).compareTo((b.value['created_at'] as int?) ?? 0);
          return c != 0 ? c : a.key.compareTo(b.key);
        });
      all = _placesOf = {};
      for (final e in rows) {
        final trigger = LocationTrigger.decode(e.value['kind'] as String?);
        if (trigger == null) continue;
        all.putIfAbsent(e.value['task_id'] as String, () => []).add((id: e.key, placeId: e.value['place_id'] as String, trigger: trigger));
      }
    }
    return all[taskId] ?? const [];
  }

  /// The places a task reminds at, as callers see them. The apps can give a task more than one.
  List<Map<String, Object?>> locationsOf(String taskId) => [
        for (final r in _locationReminders(taskId))
          {
            'name': _row('places', r.placeId)!['name'],
            'lat': _row('places', r.placeId)!['latitude'],
            'lng': _row('places', r.placeId)!['longitude'],
            'radius_m': _row('places', r.placeId)!['radius_meters'] ?? defaultRadiusMeters,
            'trigger': r.trigger == LocationTrigger.arrive ? 'enter' : 'exit',
          },
      ];

  /// The saved places, by name.
  List<Map<String, Object?>> places() => [
        for (final e in table('places').entries)
          if (_live(e.value)) _placeView(e.key),
      ]..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));

  Map<String, Object?> _placeView(String id) {
    final p = _row('places', id)!;
    return {'id': id, 'name': p['name'], 'lat': p['latitude'], 'lng': p['longitude'], 'radius_m': p['radius_meters'] ?? defaultRadiusMeters};
  }

  /// Saves a place from `name` and either `lat` and `lng` or a Google Maps `url`.
  Map<String, Object?> createPlace(Map<String, Object?> body) {
    final name = body['name'], url = body['url'];
    if (name is! String || name.trim().isEmpty || name.length > 200) throw ModelError(400, 'Give the place a name of at most 200 characters');
    var lat = body['lat'], lng = body['lng'];
    if (url is String && lat == null && lng == null) {
      final point = _pointOfLink(url);
      lat = point.latitude;
      lng = point.longitude;
    }
    if (lat is! num || lng is! num) throw ModelError(400, 'A place needs lat and lng, or a full Google Maps link as url');
    final la = lat.toDouble(), ln = lng.toDouble();
    if (!validCoordinates(la, ln)) throw ModelError(400, 'lat must be -90 to 90 and lng -180 to 180');
    for (final e in table('places').entries) {
      final p = e.value;
      if (!_live(p) || p['latitude'] is! num || p['longitude'] is! num) continue;
      if (samePlace('${p['name']}', (p['latitude'] as num).toDouble(), (p['longitude'] as num).toDouble(), name, la, ln)) return _placeView(e.key);
    }
    final id = newId();
    _save(_newPlace(id, name.trim(), la, ln, defaultLinkRadiusMeters));
    reload();
    return _placeView(id);
  }

  MapLink _pointOfLink(String url) {
    if (isShortMapLink(url)) {
      throw ModelError(400, 'That is a short Google Maps link, which holds no coordinates. Open it and use the full link, or send lat and lng');
    }
    final link = parseMapLink(url);
    if (link == null) throw ModelError(400, 'There are no coordinates in that link. Send lat and lng, or a full Google Maps link');
    return link;
  }

  List<FieldEdit> _newPlace(String id, String? name, double? lat, double? lng, int radius) => [
        FieldEdit('places', id, presentColumn, true),
        FieldEdit('places', id, 'name', name),
        FieldEdit('places', id, 'latitude', lat),
        FieldEdit('places', id, 'longitude', lng),
        FieldEdit('places', id, 'radius_meters', radius),
        FieldEdit('places', id, 'created_at', _nowSec),
        FieldEdit('places', id, 'updated_at', _nowSec),
      ];

  List<FieldEdit> _newPlaceReminder(String taskId, String placeId, LocationTrigger kind) {
    final id = newId();
    return [
      FieldEdit('location_reminders', id, presentColumn, true),
      FieldEdit('location_reminders', id, 'task_id', taskId),
      FieldEdit('location_reminders', id, 'place_id', placeId),
      FieldEdit('location_reminders', id, 'kind', kind.name),
      FieldEdit('location_reminders', id, 'created_at', _nowSec),
      FieldEdit('location_reminders', id, 'updated_at', _nowSec),
    ];
  }

  /// The edits that give [taskId] exactly the place reminders in [raw]: a list of `{"place_id", "trigger"}`.
  List<FieldEdit> _placeReminderEdits(String taskId, Object? raw) {
    const help = 'place_reminders must be a list like [{"place_id": "...", "trigger": "enter"}]';
    if (raw is! List || raw.length > 20) throw ModelError(400, help);
    final wanted = <(String, LocationTrigger)>{};
    for (final r in raw) {
      final place = r is Map ? r['place_id'] : null;
      final kind = switch (r is Map ? r['trigger'] : null) { 'enter' => LocationTrigger.arrive, 'exit' => LocationTrigger.leave, _ => null };
      if (place is! String || kind == null) throw ModelError(400, help);
      if (!_live(_row('places', place))) throw ModelError(404, 'That place is not saved');
      wanted.add((place, kind));
    }
    final have = _locationReminders(taskId);
    return [
      for (final r in have)
        if (!wanted.contains((r.placeId, r.trigger))) FieldEdit('location_reminders', r.id, presentColumn, false),
      for (final (place, kind) in wanted.difference({for (final r in have) (r.placeId, r.trigger)})) ..._newPlaceReminder(taskId, place, kind),
    ];
  }

  Map<String, Object?> taskView(String id) {
    final t = _row('tasks', id)!;
    final places = locationsOf(id);
    final due = t['due_date'] as String?;
    return {
      'id': id,
      'title': t['title'],
      'content': t['title'],
      'description': t['description'] ?? '',
      'project_id': t['project_id'],
      'section_id': t['section_id'],
      'parent_id': t['parent_id'],
      'priority': t['priority'] ?? 4,
      'labels': labelNamesOf(id),
      'due': due == null ? null : {'date': due, 'time': t['due_time'], 'recurrence': t['recurrence']},
      'deadline': t['deadline'],
      'duration_minutes': t['duration_minutes'],
      'reminders': [for (final r in _reminders(id)) r.spec],
      'location': places.firstOrNull,
      if (places.length > 1) 'locations': places,
      'place_reminders': [
        for (final r in _locationReminders(id))
          {'place_id': r.placeId, 'name': _row('places', r.placeId)!['name'], 'trigger': r.trigger == LocationTrigger.arrive ? 'enter' : 'exit'},
      ],
      'alert_mode': TaskAlert.of(t['alert_mode'] as String?).mode.name,
      'speak_title': t['speak_title'] == 1,
      'is_completed': t['completed_at'] != null,
      'completed_at': t['completed_at'] == null ? null : _iso(t['completed_at']),
      'created_at': _iso(t['created_at']),
      'updated_at': _iso(t['updated_at']),
      'order': t['sort_order'] ?? 0,
      'assignee_id': t['assignee_id'],
      'assigned_by': t['assigned_by'],
    };
  }

  /// Open tasks (and completed ones with [includeCompleted]) that are not in the trash.
  List<Map<String, Object?>> tasks({String? projectId, String? sectionId, String? parentId, String? label, bool includeCompleted = false, String? dueDate}) {
    final out = <Map<String, Object?>>[];
    final ids = table('tasks').keys.toList()..sort((a, b) => ((table('tasks')[a]!['sort_order'] as int?) ?? 0).compareTo((table('tasks')[b]!['sort_order'] as int?) ?? 0));
    for (final id in ids) {
      final t = table('tasks')[id]!;
      if (!_live(t)) continue;
      if (!includeCompleted && t['completed_at'] != null) continue;
      if (projectId != null && t['project_id'] != projectId) continue;
      if (sectionId != null && t['section_id'] != sectionId) continue;
      if (parentId != null && t['parent_id'] != parentId) continue;
      if (dueDate != null && t['due_date'] != dueDate) continue;
      if (label != null && !labelNamesOf(id).map((l) => l.toLowerCase()).contains(label.toLowerCase())) continue;
      out.add(taskView(id));
    }
    return out;
  }

  /// The later days of repeating open tasks between [from] and [to] (dates like 2026-10-19), for a calendar: each is
  /// `{task_id, date}`. A task's own date and any day up to [today] are left out; hourly repeats and the ones counted
  /// from completion (`every!`, `after`) have none.
  List<Map<String, Object?>> repeatOccurrences({required String from, required String to, required DateTime today}) {
    final first = parseIsoDate(from), last = parseIsoDate(to);
    if (first == null || last == null) throw ModelError(400, 'from and to must be dates like 2026-10-19');
    if (last.difference(first).inDays > 400) throw ModelError(400, 'Ask for at most 400 days at a time');
    final out = <Map<String, Object?>>[];
    for (final t in tasks()) {
      final due = t['due'] as Map<String, Object?>?;
      final rec = due?['recurrence'] as String?;
      if (due == null || rec == null) continue;
      final Recurrence r;
      try {
        r = parseRecurrence(rec, now);
      } on RecurrenceException {
        continue;
      }
      for (final d in occurrencesBetween(r, due: parseIsoDate(due['date'] as String)!, to: last)) {
        if (d.isBefore(first) || !d.isAfter(dateOnly(today))) continue;
        out.add({'task_id': t['id'], 'date': formatDate(d)});
      }
    }
    return out;
  }

  bool taskExists(String id) => _live(_row('tasks', id));
  bool projectExists(String id) => id == inboxId || _live(_row('projects', id));

  Map<String, Object?> projectView(String id) {
    final p = _row('projects', id) ?? const {};
    return {
      'id': id,
      'name': id == inboxId ? 'Inbox' : p['name'],
      'color': p['color'],
      'parent_id': p['parent_id'],
      'is_favorite': p['is_favorite'] == 1,
      'is_archived': p['is_archived'] == 1,
      'is_inbox': id == inboxId,
      'order': p['sort_order'] ?? 0,
      'view_options': _viewOptions(p['view_options']),
    };
  }

  /// How a project or filter is shown (layout, group, sort and the rest), or null if nobody chose yet.
  Map<String, Object?>? _viewOptions(Object? stored) =>
      stored is String && stored.isNotEmpty ? (jsonDecode(ViewOptions.decode(stored).encode()) as Map).cast<String, Object?>() : null;

  /// View options as a caller sent them, ready to store. Unknown values are refused, missing ones get the default.
  String _checkViewOptions(Object? v) {
    if (v is! Map) throw ModelError(400, 'view_options must be an object like {"layout": "board", "group": "date", "sort": "priority"}');
    void oneOf(String key, List<Enum> values) {
      if (v[key] != null && !values.any((e) => e.name == v[key])) {
        throw ModelError(400, '$key must be one of ${values.map((e) => e.name).join(', ')}');
      }
    }

    oneOf('layout', ViewLayout.values);
    oneOf('group', Grouping.values);
    oneOf('sort', SortBy.values);
    return ViewOptions.decode(jsonEncode(v)).encode();
  }

  List<Map<String, Object?>> projects() => [
        for (final id in table('projects').keys)
          if (_live(table('projects')[id])) projectView(id),
        if (table('projects')[inboxId] == null) projectView(inboxId),
      ];

  List<Map<String, Object?>> sections({String? projectId}) => [
        for (final e in table('sections').entries)
          if (_live(e.value) && (projectId == null || e.value['project_id'] == projectId))
            {'id': e.key, 'project_id': e.value['project_id'], 'name': e.value['name'], 'order': e.value['sort_order'] ?? 0, 'is_archived': e.value['is_archived'] == 1},
      ];

  List<Map<String, Object?>> labels() => [
        for (final e in table('labels').entries)
          if (_live(e.value)) {'id': e.key, 'name': e.value['name'], 'color': e.value['color'], 'is_favorite': e.value['is_favorite'] == 1},
      ];

  /// A task's comments, oldest first, each with its writer and its files. The bytes of a file are at
  /// `/v1/blobs/<hash>`.
  List<Map<String, Object?>> comments(String taskId) {
    final files = <String, List<Map<String, Object?>>>{};
    for (final e in table('attachments').entries) {
      final a = e.value;
      if (!_live(a) || a['comment_id'] is! String) continue;
      files.putIfAbsent(a['comment_id'] as String, () => []).add({
        'id': e.key,
        'file_name': a['file_name'],
        'mime_type': a['mime_type'] ?? 'application/octet-stream',
        'size_bytes': a['size_bytes'] ?? 0,
        'hash': a['hash'],
      });
    }
    return [
      for (final e in table('comments').entries)
        if (_live(e.value) && e.value['task_id'] == taskId)
          {
            'id': e.key,
            'task_id': taskId,
            'content': e.value['body'],
            'posted_at': _iso(e.value['created_at']),
            'author_id': e.value['author_id'],
            'attachments': files[e.key] ?? const <Object>[],
          },
    ]..sort((a, b) => (a['posted_at'] as String).compareTo(b['posted_at'] as String));
  }

  Map<String, Object?> _filterView(String id) {
    final f = _row('filters', id)!;
    return {
      'id': id,
      'name': f['name'],
      'query': f['query'],
      'color': f['color'],
      'is_favorite': f['is_favorite'] == 1,
      'order': f['sort_order'] ?? 0,
      'view_options': _viewOptions(f['view_options']),
    };
  }

  List<Map<String, Object?>> filters() => [
        for (final e in table('filters').entries)
          if (_live(e.value)) _filterView(e.key),
      ]..sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));

  /// The names a filter can use, with [today] as the person's own date and time.
  FilterEnv _filterEnv(DateTime today, int weekStart) {
    final shares = store.shares.infoFor(userId);
    return FilterEnv(
      now: today,
      weekStart: weekStart,
      projects: [for (final p in projects()) FilterProject(p['id'] as String, '${p['name']}', parentId: p['parent_id'] as String?)],
      sections: [for (final s in sections()) FilterSectionInfo(s['id'] as String, '${s['project_id']}', '${s['name']}')],
      currentUserId: userId,
      memberNames: {for (final s in shares) for (final m in s.members) m.userId: m.name},
      sharedProjectIds: {for (final s in shares) s.projectId},
    );
  }

  /// The open tasks that fit [query], as one list for each part between commas: `{lists: [{query, task_ids}]}`. A
  /// query that cannot be read gives `{error: {message, start, end}}` instead, saying which part is wrong.
  Map<String, Object?> runFilter(String query, {DateTime? today, int weekStart = 1}) {
    final here = today ?? now;
    final CompiledFilter filter;
    try {
      filter = parseFilter(query, _filterEnv(here, weekStart));
    } on FilterException catch (e) {
      return {'error': {'message': e.message, 'start': e.start, 'end': e.end}};
    }
    // "created: today" means the person's today, so creation times move to their clock (to the nearest quarter hour).
    final offset = Duration(minutes: 15 * (DateTime.utc(here.year, here.month, here.day, here.hour, here.minute).difference(now.toUtc()).inMinutes / 15).round());
    final open = [
      for (final view in tasks())
        () {
          final t = _row('tasks', view['id'] as String)!;
          final created = DateTime.fromMillisecondsSinceEpoch(((t['created_at'] as int?) ?? 0) * 1000, isUtc: true).add(offset);
          return FilterTask(
            id: view['id'] as String,
            title: '${t['title']}',
            description: '${t['description'] ?? ''}',
            projectId: '${t['project_id']}',
            sectionId: t['section_id'] as String?,
            parentId: t['parent_id'] as String?,
            priority: (t['priority'] as int?) ?? 4,
            dueDate: t['due_date'] as String?,
            dueTime: t['due_time'] as String?,
            recurrence: t['recurrence'] as String?,
            deadline: t['deadline'] as String?,
            labels: [for (final l in view['labels'] as List) '$l'.toLowerCase()],
            createdAt: DateTime(created.year, created.month, created.day, created.hour, created.minute, created.second),
            assigneeId: t['assignee_id'] as String?,
            assignedById: t['assigned_by'] as String?,
          );
        }(),
    ];
    return {
      'lists': [
        for (final b in filter.branches) {'query': b.text, 'task_ids': [for (final t in open) if (b.matches(t)) t.id]},
      ],
    };
  }

  List<Map<String, Object?>> reminders(String taskId) => [
        for (final r in _reminders(taskId)) {'id': r.id, 'task_id': taskId, 'spec': r.spec},
      ];

  /// The live timed reminders of every task, looked up once until the data changes.
  Map<String, List<({String id, String spec, int created})>>? _remindersOf;

  /// Oldest first; ones made together go "before the due time" first, then by time of day.
  List<({String id, String spec, int created})> _reminders(String taskId) {
    var all = _remindersOf;
    if (all == null) {
      all = _remindersOf = {};
      for (final e in table('reminders').entries) {
        if (!_live(e.value) || e.value['task_id'] is! String || e.value['spec'] is! String) continue;
        all.putIfAbsent(e.value['task_id'] as String, () => []).add((id: e.key, spec: e.value['spec'] as String, created: (e.value['created_at'] as int?) ?? 0));
      }
      int rank(String spec) {
        final s = ReminderSpec.decode(spec);
        return s == null ? 1 << 30 : (s.offsetMinutes ?? (1 << 20) + s.timeMinutes!);
      }

      for (final list in all.values) {
        list.sort((a, b) => a.created != b.created ? a.created.compareTo(b.created) : rank(a.spec).compareTo(rank(b.spec)));
      }
    }
    return all[taskId] ?? const [];
  }

  /// The edits that give [taskId] exactly the timed reminders in [raw]: a list like `["30m", "14:00"]`, where `30m` is
  /// minutes before the due time and `14:00` a time on the due day. Words such as "1 hour before" are understood too.
  List<FieldEdit> _reminderEdits(String taskId, Object? raw) {
    const help = 'reminders must be a list like ["30m", "14:00"]';
    if (raw is! List || raw.length > 20) throw ModelError(400, help);
    final wanted = <String>{};
    for (final r in raw) {
      final spec = r is String ? ReminderSpec.decode(r) ?? parseReminderText(r) : null;
      if (spec == null) throw ModelError(400, help);
      wanted.add(spec.encode());
    }
    final have = _reminders(taskId);
    final edits = <FieldEdit>[
      for (final r in have)
        if (!wanted.contains(r.spec)) FieldEdit('reminders', r.id, presentColumn, false),
    ];
    for (final spec in wanted.difference({for (final r in have) r.spec})) {
      final id = newId();
      edits.addAll([
        FieldEdit('reminders', id, presentColumn, true),
        FieldEdit('reminders', id, 'task_id', taskId),
        FieldEdit('reminders', id, 'spec', spec),
        FieldEdit('reminders', id, 'created_at', _nowSec),
        FieldEdit('reminders', id, 'updated_at', _nowSec),
      ]);
    }
    return edits;
  }

  /// Completions, newest first, optionally only those on or after [since].
  List<Map<String, Object?>> completed({DateTime? since, DateTime? until, int limit = 200}) {
    final out = <Map<String, Object?>>[];
    for (final e in table('completions').entries) {
      final at = e.value['completed_at'] as int?;
      if (at == null) continue;
      final when = DateTime.fromMillisecondsSinceEpoch(at * 1000, isUtc: true);
      if (since != null && when.isBefore(since)) continue;
      if (until != null && !when.isBefore(until)) continue;
      final task = _row('tasks', e.value['task_id'] as String);
      out.add({
        'id': e.key,
        'task_id': e.value['task_id'],
        'title': task?['title'],
        'project_id': task?['project_id'],
        'completed_at': when.toIso8601String(),
        'due_date': e.value['due_date'],
        'due_time': e.value['due_time'],
      });
    }
    out.sort((a, b) => (b['completed_at'] as String).compareTo(a['completed_at'] as String));
    return out.take(limit).toList();
  }

  // ---------------------------------------------------------------------------
  // Checking what a caller sent
  // ---------------------------------------------------------------------------

  String _title(Object? v) {
    if (v is! String || v.trim().isEmpty) throw ModelError(400, 'A task needs a title');
    if (v.trim().length > 500) throw ModelError(400, 'Titles are limited to 500 characters');
    return v.trim();
  }

  String _name(Object? v, String what) {
    if (v is! String || v.trim().isEmpty) throw ModelError(400, 'A $what needs a name');
    if (v.trim().length > 200) throw ModelError(400, 'A $what name is limited to 200 characters');
    return v.trim();
  }

  /// Checks that [who] can be given tasks of [project]: a member of it, or null for nobody.
  String? _assignee(Object? who, String project) {
    if (who == null) return null;
    if (who is! String) throw ModelError(400, 'assignee_id must be the id of a member, or null');
    if (store.shares.roleIn(project, who) == null) throw ModelError(400, 'That person is not in this project');
    return who;
  }

  void _checkWhen({String? date, String? time, String? recurrence, String? deadline}) {
    if (date != null && parseIsoDate(date) == null) throw ModelError(400, 'due_date must be YYYY-MM-DD');
    if (deadline != null && parseIsoDate(deadline) == null) throw ModelError(400, 'deadline must be YYYY-MM-DD');
    if (time != null) {
      if (parseClock(time) == null) throw ModelError(400, 'due_time must be HH:MM');
      if (date == null) throw ModelError(400, 'A time needs a due_date');
    }
    if (recurrence != null) {
      if (date == null) throw ModelError(400, 'A repeat needs a due_date');
      try {
        parseRecurrence(recurrence, now);
      } on RecurrenceException catch (e) {
        throw ModelError(400, 'Cannot read that repeat: ${e.message}');
      }
    }
  }

  int _taskDepth(String? parentId) {
    var depth = 0;
    var cursor = parentId;
    final seen = <String>{};
    while (cursor != null && seen.add(cursor)) {
      depth++;
      cursor = _row('tasks', cursor)?['parent_id'] as String?;
    }
    return depth;
  }

  int _nextOrder(String table, bool Function(Map<String, Object?>) inGroup) {
    var maxOrder = -1;
    for (final r in this.table(table).values) {
      if (_live(r) && inGroup(r)) {
        final o = r['sort_order'];
        if (o is int && o > maxOrder) maxOrder = o;
      }
    }
    return maxOrder + 1;
  }

  List<FieldEdit> _labelEdits(String taskId, List<String> names) {
    final edits = <FieldEdit>[];
    final wanted = <String>{};
    for (final raw in names) {
      final name = raw.trim().replaceFirst(RegExp(r'^[%@]'), '');
      if (name.isEmpty) continue;
      String? id;
      for (final e in table('labels').entries) {
        if (_live(e.value) && (e.value['name'] as String).toLowerCase() == name.toLowerCase()) id = e.key;
      }
      if (id == null) {
        id = newId();
        edits.addAll(_newLabel(id, name));
        // Later lookups in the same request see it.
        table('labels')[id] = {'name': name, 'deleted_at': null};
      }
      wanted.add(id);
    }
    final have = {
      for (final key in table('task_labels').keys)
        if (key.startsWith('$taskId|')) key.substring(taskId.length + 1),
    };
    for (final l in wanted.difference(have)) {
      edits.add(FieldEdit('task_labels', '$taskId|$l', presentColumn, true));
    }
    for (final l in have.difference(wanted)) {
      edits.add(FieldEdit('task_labels', '$taskId|$l', presentColumn, false));
    }
    return edits;
  }

  List<FieldEdit> _newLabel(String id, String name) => [
        FieldEdit('labels', id, presentColumn, true),
        FieldEdit('labels', id, 'name', name),
        FieldEdit('labels', id, 'color', 0xFF8D75B4),
        FieldEdit('labels', id, 'is_favorite', 0),
        FieldEdit('labels', id, 'sort_order', _nextOrder('labels', (_) => true)),
        FieldEdit('labels', id, 'created_at', _nowSec),
        FieldEdit('labels', id, 'updated_at', _nowSec),
      ];

  /// The edits that give [taskId] exactly the location reminder [raw] asks for: null takes all of them off, an object
  /// (`name`, `lat`, `lng`, `radius_m`, `trigger`, or a Google Maps link as `url`) leaves that one. What is left out
  /// comes from the saved place of that name, or, with no place given at all, from the reminder the task has.
  List<FieldEdit> _locationEdits(String taskId, Object? raw) {
    final have = _locationReminders(taskId);
    final edits = <FieldEdit>[];
    void drop(String id) => edits.add(FieldEdit('location_reminders', id, presentColumn, false));
    if (raw == null) {
      for (final r in have) {
        drop(r.id);
      }
      return edits;
    }
    if (raw is! Map) throw ModelError(400, 'location must be an object like {"name": "Work", "lat": 36.19, "lng": 43.96}, or null');
    const known = {'name', 'lat', 'lng', 'radius_m', 'trigger', 'url'};
    for (final k in raw.keys) {
      if (!known.contains(k)) throw ModelError(400, 'location has no field "$k"; it takes ${known.join(', ')}');
    }

    double? number(String key) {
      final v = raw[key];
      if (v == null) return null;
      if (v is! num) throw ModelError(400, 'location.$key must be a number');
      return v.toDouble();
    }

    String? text(String key) {
      final v = raw[key];
      if (v == null) return null;
      if (v is! String || v.trim().isEmpty || v.length > 4000) throw ModelError(400, 'location.$key must be text');
      return v.trim();
    }

    var name = text('name');
    if (name != null && name.length > 200) throw ModelError(400, 'location.name is limited to 200 characters');
    var lat = number('lat'), lng = number('lng');
    if ((lat == null) != (lng == null)) throw ModelError(400, 'location needs both lat and lng');
    final radius = raw['radius_m'];
    if (radius != null && (radius is! num || radius != radius.roundToDouble() || radius < minRadiusMeters || radius > maxRadiusMeters)) {
      throw ModelError(400, 'location.radius_m must be a whole number of metres from $minRadiusMeters to $maxRadiusMeters');
    }
    final wantedRadius = (radius as num?)?.toInt();
    final trigger = switch (raw['trigger']) {
      null => null,
      'enter' => LocationTrigger.arrive,
      'exit' => LocationTrigger.leave,
      _ => throw ModelError(400, 'location.trigger must be "enter" or "exit"'),
    };

    final url = text('url');
    if (url != null && lat == null) {
      final link = _pointOfLink(url);
      lat = link.latitude;
      lng = link.longitude;
      name ??= link.label;
    }

    final places = table('places');
    String? place;
    final samePlaceAsNow = lat == null && name == null;
    if (samePlaceAsNow) {
      if (have.isEmpty) throw ModelError(400, 'location needs lat and lng, a Google Maps url, or the name of a saved place');
      place = have.first.placeId; // only the radius or the trigger changes
    } else if (lat == null) {
      final named = [for (final e in places.entries) if (_live(e.value) && '${e.value['name']}'.toLowerCase() == name!.toLowerCase()) e.key];
      if (named.length > 1) throw ModelError(400, 'More than one saved place is called "$name": send lat and lng too');
      if (named.isEmpty) throw ModelError(400, 'No saved place is called "$name": send lat and lng too');
      place = named.single;
    } else {
      if (!validCoordinates(lat, lng!)) throw ModelError(400, 'lat must be -90 to 90 and lng -180 to 180');
      name ??= MapLink(latitude: lat, longitude: lng).label;
      for (final e in places.entries) {
        final p = e.value;
        if (!_live(p) || p['latitude'] is! num || p['longitude'] is! num) continue;
        if (!samePlace('${p['name']}', (p['latitude'] as num).toDouble(), (p['longitude'] as num).toDouble(), name, lat, lng)) continue;
        place = e.key;
        if (wantedRadius == null || p['radius_meters'] == wantedRadius) break; // the best match there can be
      }
    }

    final stamp = _nowSec;
    if (place != null && wantedRadius != null && _row('places', place)!['radius_meters'] != wantedRadius) {
      final p = _row('places', place)!;
      final usedElsewhere = table('location_reminders').values.any((r) => _live(r) && r['place_id'] == place && r['task_id'] != taskId);
      if (usedElsewhere) {
        // Other tasks count on that circle: this one gets its own.
        name = p['name'] as String;
        lat = (p['latitude'] as num).toDouble();
        lng = (p['longitude'] as num).toDouble();
        place = null;
      } else {
        edits
          ..add(FieldEdit('places', place, 'radius_meters', wantedRadius))
          ..add(FieldEdit('places', place, 'updated_at', stamp));
      }
    }
    if (place == null) {
      place = newId();
      edits.addAll(_newPlace(place, name, lat, lng, wantedRadius ?? defaultLinkRadiusMeters));
    }

    final kind = trigger ?? (samePlaceAsNow ? have.first.trigger : LocationTrigger.arrive);
    var kept = false;
    for (final r in have) {
      if (!kept && r.placeId == place && r.trigger == kind) {
        kept = true;
      } else {
        drop(r.id);
      }
    }
    if (!kept) edits.addAll(_newPlaceReminder(taskId, place, kind));
    return edits;
  }

  String _alertMode(Object? v) {
    final mode = v is String ? AlertMode.decode(v) : null;
    if (mode == null) throw ModelError(400, 'alert_mode must be ${[for (final m in AlertMode.values) '"${m.name}"'].join(' or ')}');
    return mode.name;
  }

  int _speakTitle(Object? v) {
    if (v is! bool) throw ModelError(400, 'speak_title must be true or false');
    return v ? 1 : 0;
  }

  // ---------------------------------------------------------------------------
  // Tasks
  // ---------------------------------------------------------------------------

  /// Makes a task from [body] (title or content, description, project_id,
  /// section_id, parent_id, priority, labels, due_date, due_time, recurrence,
  /// deadline, duration_minutes, location, alert_mode, speak_title). Returns the new task.
  Map<String, Object?> createTask(Map<String, Object?> body) {
    final title = _title(body['title'] ?? body['content']);
    var project = (body['project_id'] as String?) ?? inboxId;
    String? section = body['section_id'] as String?;
    final parent = body['parent_id'] as String?;
    if (parent != null) {
      final p = _row('tasks', parent);
      if (!_live(p)) throw ModelError(404, 'The parent task does not exist');
      if (_taskDepth(parent) + 1 > maxTaskDepth) throw ModelError(400, 'Sub-tasks go at most $maxTaskDepth levels deep');
      project = p!['project_id'] as String;
      section = p['section_id'] as String?;
    }
    if (!projectExists(project)) throw ModelError(404, 'The project does not exist');
    if (section != null && (!_live(_row('sections', section)) || _row('sections', section)!['project_id'] != project)) {
      throw ModelError(400, 'That section is not in that project');
    }
    final priority = body['priority'] ?? 4;
    if (priority is! int || priority < 1 || priority > 4) throw ModelError(400, 'priority must be 1 (urgent) to 4');
    final description = body['description'] ?? '';
    if (description is! String || description.length > 20000) throw ModelError(400, 'description must be text of at most 20000 characters');
    final date = body['due_date'] as String?, time = body['due_time'] as String?, rec = body['recurrence'] as String?, deadline = body['deadline'] as String?;
    _checkWhen(date: date, time: time, recurrence: rec, deadline: deadline);
    final dur = body['duration_minutes'];
    if (dur != null && (dur is! int || dur < 1 || dur > 14400)) throw ModelError(400, 'duration_minutes must be 1 to 14400');
    final assignee = _assignee(body['assignee_id'], project);
    final labels = body['labels'];
    if (labels != null && (labels is! List || labels.any((l) => l is! String))) throw ModelError(400, 'labels must be a list of names');

    final id = newId();
    final stamp = _nowSec;
    final edits = <FieldEdit>[
      FieldEdit('tasks', id, presentColumn, true),
      FieldEdit('tasks', id, 'title', title),
      FieldEdit('tasks', id, 'description', description),
      FieldEdit('tasks', id, 'project_id', project),
      if (section != null) FieldEdit('tasks', id, 'section_id', section),
      if (parent != null) FieldEdit('tasks', id, 'parent_id', parent),
      FieldEdit('tasks', id, 'priority', priority),
      if (date != null) FieldEdit('tasks', id, 'due_date', date),
      if (time != null) FieldEdit('tasks', id, 'due_time', time),
      if (rec != null) FieldEdit('tasks', id, 'recurrence', rec),
      if (deadline != null) FieldEdit('tasks', id, 'deadline', deadline),
      if (dur != null) FieldEdit('tasks', id, 'duration_minutes', dur),
      if (assignee != null) FieldEdit('tasks', id, 'assignee_id', assignee),
      if (assignee != null) FieldEdit('tasks', id, 'assigned_by', userId),
      if (body['alert_mode'] != null) FieldEdit('tasks', id, 'alert_mode', _alertMode(body['alert_mode'])),
      if (body['speak_title'] != null) FieldEdit('tasks', id, 'speak_title', _speakTitle(body['speak_title'])),
      FieldEdit('tasks', id, 'sort_order', _nextOrder('tasks', (r) => r['project_id'] == project && r['parent_id'] == parent)),
      FieldEdit('tasks', id, 'is_collapsed', 0),
      FieldEdit('tasks', id, 'created_at', stamp),
      FieldEdit('tasks', id, 'updated_at', stamp),
    ];
    table('tasks')[id] = {'title': title, 'project_id': project, 'deleted_at': null};
    if (body['location'] != null) edits.addAll(_locationEdits(id, body['location']));
    if (body['reminders'] != null) edits.addAll(_reminderEdits(id, body['reminders']));
    if (labels is List) edits.addAll(_labelEdits(id, labels.cast<String>()));
    _save(edits);
    reload();
    return taskView(id);
  }

  /// Changes the fields present in [body] (same names as [createTask]; null clears a date, time, repeat, deadline, section
  /// or location).
  Map<String, Object?> updateTask(String id, Map<String, Object?> body) {
    final t = _row('tasks', id);
    if (!_live(t)) throw ModelError(404, 'No such task');
    final edits = <FieldEdit>[];
    void set(String col, Object? v) {
      if (t![col] != v) edits.add(FieldEdit('tasks', id, col, v));
    }

    if (body.containsKey('title') || body.containsKey('content')) set('title', _title(body['title'] ?? body['content']));
    if (body.containsKey('description')) {
      final d = body['description'];
      if (d is! String || d.length > 20000) throw ModelError(400, 'description must be text of at most 20000 characters');
      set('description', d);
    }
    if (body.containsKey('priority')) {
      final p = body['priority'];
      if (p is! int || p < 1 || p > 4) throw ModelError(400, 'priority must be 1 (urgent) to 4');
      set('priority', p);
    }
    final date = body.containsKey('due_date') ? body['due_date'] as String? : t!['due_date'] as String?;
    final time = body.containsKey('due_time') ? body['due_time'] as String? : (body.containsKey('due_date') && date == null ? null : t!['due_time'] as String?);
    final rec = body.containsKey('recurrence') ? body['recurrence'] as String? : (body.containsKey('due_date') && date == null ? null : t!['recurrence'] as String?);
    final deadline = body.containsKey('deadline') ? body['deadline'] as String? : t!['deadline'] as String?;
    if (body.containsKey('due_date') || body.containsKey('due_time') || body.containsKey('recurrence') || body.containsKey('deadline')) {
      _checkWhen(date: date, time: time, recurrence: rec, deadline: deadline);
      set('due_date', date);
      set('due_time', time);
      set('recurrence', rec);
      set('deadline', deadline);
    }
    if (body.containsKey('duration_minutes')) {
      final d = body['duration_minutes'];
      if (d != null && (d is! int || d < 1 || d > 14400)) throw ModelError(400, 'duration_minutes must be 1 to 14400');
      set('duration_minutes', d);
    }
    // A task from before these fields existed has neither; writing the default to it would be a change of nothing.
    if (body.containsKey('alert_mode') && _alertMode(body['alert_mode']) != TaskAlert.of(t!['alert_mode'] as String?).mode.name) {
      set('alert_mode', _alertMode(body['alert_mode']));
    }
    if (body.containsKey('speak_title') && _speakTitle(body['speak_title']) != (t!['speak_title'] ?? 0)) {
      set('speak_title', _speakTitle(body['speak_title']));
    }
    if (body.containsKey('location')) edits.addAll(_locationEdits(id, body['location']));
    if (body.containsKey('place_reminders')) edits.addAll(_placeReminderEdits(id, body['place_reminders'] ?? const <Object>[]));
    if (body.containsKey('reminders')) edits.addAll(_reminderEdits(id, body['reminders'] ?? const <String>[]));
    if (body.containsKey('project_id') || body.containsKey('section_id') || body.containsKey('parent_id')) {
      var project = body.containsKey('project_id') ? body['project_id'] as String? : t!['project_id'] as String;
      var section = body.containsKey('section_id') ? body['section_id'] as String? : (body.containsKey('project_id') ? null : t!['section_id'] as String?);
      var parent = body.containsKey('parent_id') ? body['parent_id'] as String? : (body.containsKey('project_id') ? null : t!['parent_id'] as String?);
      if (parent != null) {
        if (parent == id || _descendants(id).contains(parent)) throw ModelError(400, 'A task cannot go inside itself');
        final p = _row('tasks', parent);
        if (!_live(p)) throw ModelError(404, 'The parent task does not exist');
        project = p!['project_id'] as String;
        section = p['section_id'] as String?;
      }
      if (project == null || !projectExists(project)) throw ModelError(404, 'The project does not exist');
      if (section != null && (!_live(_row('sections', section)) || _row('sections', section)!['project_id'] != project)) {
        throw ModelError(400, 'That section is not in that project');
      }
      set('project_id', project);
      set('section_id', section);
      set('parent_id', parent);
      // Someone who is not in the new project cannot keep the task.
      void leave(String task) {
        final who = _row('tasks', task)!['assignee_id'];
        if (who is! String || project == _row('tasks', task)!['project_id'] || store.shares.roleIn(project!, who) != null) return;
        if (task == id && body.containsKey('assignee_id')) return;
        edits..add(FieldEdit('tasks', task, 'assignee_id', null))..add(FieldEdit('tasks', task, 'assigned_by', null));
      }

      leave(id);
      // Sub-tasks travel with their parent.
      for (final d in _descendants(id)) {
        leave(d);
        final dr = _row('tasks', d)!;
        if (dr['project_id'] != project) edits.add(FieldEdit('tasks', d, 'project_id', project));
        if (dr['section_id'] != section) edits.add(FieldEdit('tasks', d, 'section_id', section));
      }
    }
    if (body.containsKey('assignee_id')) {
      final project = edits.where((e) => e.row == id && e.col == 'project_id').firstOrNull?.value ?? t!['project_id'];
      final who = _assignee(body['assignee_id'], project as String);
      if (who != t!['assignee_id']) {
        set('assignee_id', who);
        set('assigned_by', who == null ? null : userId);
      }
    }
    final labels = body['labels'];
    if (body.containsKey('labels')) {
      if (labels is! List || labels.any((l) => l is! String)) throw ModelError(400, 'labels must be a list of names');
      edits.addAll(_labelEdits(id, labels.cast<String>()));
    }
    if (edits.isNotEmpty) {
      edits.add(FieldEdit('tasks', id, 'updated_at', _nowSec));
      _save(edits);
      reload();
    }
    return taskView(id);
  }

  /// Puts the listed tasks in this order: their `order` becomes 0, 1, 2... in the sequence given (drag and drop in
  /// a list or board). Only the tasks named change; give the tasks of one section (or one parent) together.
  void reorderTasks(Object? ids) => _reorder('tasks', ids);

  /// The same for sections of a project.
  void reorderSections(Object? ids) => _reorder('sections', ids);

  void _reorder(String tableName, Object? ids) {
    if (ids is! List || ids.any((i) => i is! String) || ids.length > 1000) throw ModelError(400, 'Send {"ids": [...]}: at most 1000 ids, as text');
    final list = ids.cast<String>();
    if (list.toSet().length != list.length) throw ModelError(400, 'An id is listed twice');
    final stamp = _nowSec;
    final edits = <FieldEdit>[];
    for (var i = 0; i < list.length; i++) {
      final row = _row(tableName, list[i]);
      if (!_live(row)) throw ModelError(404, 'Not found: ${list[i]}');
      if ((row!['sort_order'] as int?) != i) {
        edits
          ..add(FieldEdit(tableName, list[i], 'sort_order', i))
          ..add(FieldEdit(tableName, list[i], 'updated_at', stamp));
      }
    }
    if (edits.isNotEmpty) {
      _save(edits);
      reload();
    }
  }

  Set<String> _descendants(String id) {
    final out = <String>{};
    final queue = [id];
    while (queue.isNotEmpty) {
      final cur = queue.removeLast();
      for (final e in table('tasks').entries) {
        if (_live(e.value) && e.value['parent_id'] == cur && out.add(e.key)) queue.add(e.key);
      }
    }
    return out;
  }

  /// Completes a task as the app does: a repeating task moves to its next date,
  /// anything else is marked done (with [withSubtasks] its open sub-tasks too).
  /// Every completion is logged.
  Map<String, Object?> closeTask(String id, {bool withSubtasks = false}) {
    final t = _row('tasks', id);
    if (!_live(t)) throw ModelError(404, 'No such task');
    if (t!['completed_at'] != null) return taskView(id);
    final stamp = _nowSec;
    final edits = <FieldEdit>[];
    final completion = newId();
    edits
      ..add(FieldEdit('completions', completion, presentColumn, true))
      ..add(FieldEdit('completions', completion, 'task_id', id))
      ..add(FieldEdit('completions', completion, 'completed_at', stamp))
      ..add(FieldEdit('completions', completion, 'due_date', t['due_date']))
      ..add(FieldEdit('completions', completion, 'due_time', t['due_time']));
    NextDue? next;
    final rec = t['recurrence'] as String?;
    final due = t['due_date'] as String?;
    if (rec != null && due != null) {
      try {
        next = nextDueAfterCompletion(recurrence: parseRecurrence(rec, now), dueDate: due, dueTime: t['due_time'] as String?, completedAt: now);
      } on RecurrenceException {
        next = null; // an unreadable repeat just completes the task
      }
    }
    if (next != null) {
      edits
        ..add(FieldEdit('tasks', id, 'due_date', next.date))
        ..add(FieldEdit('tasks', id, 'due_time', next.time))
        ..add(FieldEdit('tasks', id, 'updated_at', stamp));
      for (final d in _descendants(id)) {
        if (_row('tasks', d)!['completed_at'] != null) edits..add(FieldEdit('tasks', d, 'completed_at', null))..add(FieldEdit('tasks', d, 'updated_at', stamp));
      }
    } else {
      for (final target in [id, if (withSubtasks) ..._descendants(id)]) {
        if (_row('tasks', target)!['completed_at'] == null) {
          edits..add(FieldEdit('tasks', target, 'completed_at', stamp))..add(FieldEdit('tasks', target, 'updated_at', stamp));
        }
      }
    }
    _save(edits);
    reload();
    return taskView(id);
  }

  Map<String, Object?> reopenTask(String id) {
    final t = _row('tasks', id);
    if (!_live(t)) throw ModelError(404, 'No such task');
    if (t!['completed_at'] == null) return taskView(id);
    // Take the latest completion out of the history, as the app does.
    String? last;
    var lastAt = -1;
    for (final e in table('completions').entries) {
      final at = e.value['completed_at'] as int? ?? 0;
      if (e.value['task_id'] == id && at > lastAt) {
        last = e.key;
        lastAt = at;
      }
    }
    _save([
      FieldEdit('tasks', id, 'completed_at', null),
      FieldEdit('tasks', id, 'updated_at', _nowSec),
      if (last != null) FieldEdit('completions', last, presentColumn, false),
    ]);
    reload();
    return taskView(id);
  }

  /// Moves a task and its sub-tasks to the trash (the app keeps them for 30 days).
  void deleteTask(String id) {
    if (!_live(_row('tasks', id))) throw ModelError(404, 'No such task');
    final stamp = _nowSec;
    final edits = <FieldEdit>[];
    for (final target in [id, ..._descendants(id)]) {
      edits..add(FieldEdit('tasks', target, 'deleted_at', stamp))..add(FieldEdit('tasks', target, 'updated_at', stamp));
    }
    _save(edits);
    reload();
  }

  // ---------------------------------------------------------------------------
  // Projects, sections, labels, comments
  // ---------------------------------------------------------------------------

  /// How deep a project sits: 1 at the top level, 0 for no project.
  int _projectLevel(String? id) {
    var level = 0;
    for (var c = id; c != null && level < 10; c = _row('projects', c)?['parent_id'] as String?) {
      if (_live(_row('projects', c))) level++;
    }
    return level;
  }

  Iterable<String> _subProjects(String id) => [
        for (final e in table('projects').entries)
          if (_live(e.value) && e.value['parent_id'] == id) e.key,
      ];

  void _checkProjectMove(String id, Object? parent) {
    if (parent == null) return;
    if (parent is! String || !projectExists(parent)) throw ModelError(404, 'The parent project does not exist');
    if (parent == inboxId) throw ModelError(400, 'A project cannot go inside the Inbox');
    String? c = parent;
    for (var i = 0; c != null && i < 10; i++, c = _row('projects', c)?['parent_id'] as String?) {
      if (c == id) throw ModelError(400, 'A project cannot go inside itself');
    }
    int height(String p, [int guard = 0]) => guard > 10 ? 0 : _subProjects(p).fold(1, (h, k) => max(h, 1 + height(k, guard + 1)));
    if (_projectLevel(parent) + height(id) > maxProjectDepth) throw ModelError(400, 'Projects go at most $maxProjectDepth levels deep');
  }

  Map<String, Object?> createProject(Map<String, Object?> body) {
    final name = _name(body['name'], 'project');
    final parent = body['parent_id'] as String?;
    if (parent != null && !projectExists(parent)) throw ModelError(404, 'The parent project does not exist');
    if (parent == inboxId) throw ModelError(400, 'A project cannot go inside the Inbox');
    if (_projectLevel(parent) >= maxProjectDepth) throw ModelError(400, 'Projects go at most $maxProjectDepth levels deep');
    final color = body['color'] ?? 0xFF57927C;
    if (color is! int) throw ModelError(400, 'color must be a number such as 0xFF57927C');
    final id = newId();
    final stamp = _nowSec;
    _save([
      FieldEdit('projects', id, presentColumn, true),
      FieldEdit('projects', id, 'name', name),
      FieldEdit('projects', id, 'color', color),
      if (parent != null) FieldEdit('projects', id, 'parent_id', parent),
      FieldEdit('projects', id, 'is_favorite', body['is_favorite'] == true ? 1 : 0),
      FieldEdit('projects', id, 'is_archived', 0),
      FieldEdit('projects', id, 'sort_order', _nextOrder('projects', (r) => r['parent_id'] == parent)),
      FieldEdit('projects', id, 'created_at', stamp),
      FieldEdit('projects', id, 'updated_at', stamp),
    ]);
    reload();
    return projectView(id);
  }

  Map<String, Object?> updateProject(String id, Map<String, Object?> body) {
    // How the Inbox is shown can be changed; the Inbox itself cannot.
    if (id == inboxId && body.keys.any((k) => k != 'view_options')) throw ModelError(400, 'The Inbox cannot be changed');
    if (id != inboxId && !_live(_row('projects', id))) throw ModelError(404, 'No such project');
    final p = _row('projects', id) ?? const <String, Object?>{};
    final edits = <FieldEdit>[];
    if (body.containsKey('name')) edits.add(FieldEdit('projects', id, 'name', _name(body['name'], 'project')));
    if (body.containsKey('color')) {
      if (body['color'] is! int) throw ModelError(400, 'color must be a number');
      edits.add(FieldEdit('projects', id, 'color', body['color']));
    }
    if (body.containsKey('is_favorite')) edits.add(FieldEdit('projects', id, 'is_favorite', body['is_favorite'] == true ? 1 : 0));
    if (body.containsKey('is_archived')) edits.add(FieldEdit('projects', id, 'is_archived', body['is_archived'] == true ? 1 : 0));
    if (body.containsKey('parent_id') && body['parent_id'] != p['parent_id']) {
      final parent = body['parent_id'] as String?;
      _checkProjectMove(id, parent);
      edits
        ..add(FieldEdit('projects', id, 'parent_id', parent))
        ..add(FieldEdit('projects', id, 'sort_order', _nextOrder('projects', (r) => r['parent_id'] == parent)));
    }
    if (body.containsKey('view_options')) edits.add(FieldEdit('projects', id, 'view_options', _checkViewOptions(body['view_options'])));
    edits.removeWhere((e) => p[e.col] == e.value);
    if (edits.isNotEmpty) {
      edits.add(FieldEdit('projects', id, 'updated_at', _nowSec));
      _save(edits);
      reload();
    }
    return projectView(id);
  }

  /// Trashes a project; its tasks go to the Inbox unless [deleteTasks], and its sub-projects move up one level.
  void deleteProject(String id, {bool deleteTasks = false}) {
    if (id == inboxId) throw ModelError(400, 'The Inbox cannot be deleted');
    if (!_live(_row('projects', id))) throw ModelError(404, 'No such project');
    final stamp = _nowSec;
    final edits = <FieldEdit>[FieldEdit('projects', id, 'deleted_at', stamp), FieldEdit('projects', id, 'updated_at', stamp)];
    for (final sub in _subProjects(id)) {
      edits..add(FieldEdit('projects', sub, 'parent_id', _row('projects', id)!['parent_id']))..add(FieldEdit('projects', sub, 'updated_at', stamp));
    }
    for (final e in table('tasks').entries) {
      if (!_live(e.value) || e.value['project_id'] != id) continue;
      if (deleteTasks) {
        edits..add(FieldEdit('tasks', e.key, 'deleted_at', stamp))..add(FieldEdit('tasks', e.key, 'updated_at', stamp));
      } else {
        edits
          ..add(FieldEdit('tasks', e.key, 'project_id', inboxId))
          ..add(FieldEdit('tasks', e.key, 'section_id', null))
          ..add(FieldEdit('tasks', e.key, 'updated_at', stamp));
      }
    }
    for (final e in table('sections').entries) {
      if (_live(e.value) && e.value['project_id'] == id) edits..add(FieldEdit('sections', e.key, 'deleted_at', stamp))..add(FieldEdit('sections', e.key, 'updated_at', stamp));
    }
    _save(edits);
    reload();
  }

  Map<String, Object?> createSection(Map<String, Object?> body) {
    final project = body['project_id'];
    if (project is! String || !projectExists(project)) throw ModelError(404, 'The project does not exist');
    final name = _name(body['name'], 'section');
    final id = newId();
    final stamp = _nowSec;
    _save([
      FieldEdit('sections', id, presentColumn, true),
      FieldEdit('sections', id, 'project_id', project),
      FieldEdit('sections', id, 'name', name),
      FieldEdit('sections', id, 'sort_order', _nextOrder('sections', (r) => r['project_id'] == project)),
      FieldEdit('sections', id, 'is_collapsed', 0),
      FieldEdit('sections', id, 'is_archived', 0),
      FieldEdit('sections', id, 'created_at', stamp),
      FieldEdit('sections', id, 'updated_at', stamp),
    ]);
    reload();
    return sections(projectId: project).firstWhere((s) => s['id'] == id);
  }

  Map<String, Object?> updateSection(String id, Map<String, Object?> body) {
    final s = _row('sections', id);
    if (!_live(s)) throw ModelError(404, 'No such section');
    if (body.containsKey('name')) {
      final name = _name(body['name'], 'section');
      if (name != s!['name']) {
        _save([FieldEdit('sections', id, 'name', name), FieldEdit('sections', id, 'updated_at', _nowSec)]);
        reload();
      }
    }
    return sections().firstWhere((x) => x['id'] == id);
  }

  void deleteSection(String id) {
    if (!_live(_row('sections', id))) throw ModelError(404, 'No such section');
    final stamp = _nowSec;
    final edits = <FieldEdit>[FieldEdit('sections', id, 'deleted_at', stamp), FieldEdit('sections', id, 'updated_at', stamp)];
    for (final e in table('tasks').entries) {
      if (_live(e.value) && e.value['section_id'] == id) edits..add(FieldEdit('tasks', e.key, 'section_id', null))..add(FieldEdit('tasks', e.key, 'updated_at', stamp));
    }
    _save(edits);
    reload();
  }

  Map<String, Object?> createLabel(Map<String, Object?> body) {
    final name = _name(body['name'], 'label').replaceFirst(RegExp(r'^[%@]'), '');
    for (final l in labels()) {
      if ((l['name'] as String).toLowerCase() == name.toLowerCase()) return l;
    }
    final id = newId();
    _save(_newLabel(id, name));
    reload();
    return labels().firstWhere((l) => l['id'] == id);
  }

  /// Renames or recolours a label (every task that carries it shows the change).
  Map<String, Object?> updateLabel(String id, Map<String, Object?> body) {
    final l = _row('labels', id);
    if (!_live(l)) throw ModelError(404, 'No such label');
    final edits = <FieldEdit>[];
    if (body.containsKey('name')) {
      final name = _name(body['name'], 'label').replaceFirst(RegExp(r'^[%@]'), '');
      if (name.isEmpty) throw ModelError(400, 'A label needs a name');
      for (final other in labels()) {
        if (other['id'] != id && (other['name'] as String).toLowerCase() == name.toLowerCase()) {
          throw ModelError(400, 'A label called "$name" already exists');
        }
      }
      if (name != l!['name']) edits.add(FieldEdit('labels', id, 'name', name));
    }
    if (body.containsKey('color')) {
      if (body['color'] is! int) throw ModelError(400, 'color must be a number');
      if (body['color'] != l!['color']) edits.add(FieldEdit('labels', id, 'color', body['color']));
    }
    if (body.containsKey('is_favorite')) {
      final v = body['is_favorite'] == true ? 1 : 0;
      if (v != l!['is_favorite']) edits.add(FieldEdit('labels', id, 'is_favorite', v));
    }
    if (edits.isNotEmpty) {
      edits.add(FieldEdit('labels', id, 'updated_at', _nowSec));
      _save(edits);
      reload();
    }
    return labels().firstWhere((x) => x['id'] == id);
  }

  void deleteLabel(String id) {
    if (!_live(_row('labels', id))) throw ModelError(404, 'No such label');
    final edits = <FieldEdit>[FieldEdit('labels', id, presentColumn, false)];
    for (final key in table('task_labels').keys) {
      if (key.endsWith('|$id')) edits.add(FieldEdit('task_labels', key, presentColumn, false));
    }
    _save(edits);
    reload();
  }

  /// The file a comment brings, checked: `{file_name, mime_type, size_bytes, hash}`, uploaded before to
  /// `/v1/blobs/<hash>`.
  ({String name, String mime, int size, String hash})? _checkAttachment(Object? v, int? Function(String hash)? stored) {
    if (v == null) return null;
    final hash = v is Map ? v['hash'] : null, name = v is Map ? v['file_name'] : null, mime = v is Map ? v['mime_type'] : null;
    if (hash is! String || !isBlobHash(hash) || name is! String || name.trim().isEmpty || name.length > 255) {
      throw ModelError(400, 'attachment must be {"file_name", "mime_type", "hash"}, with hash the SHA-256 of the file');
    }
    if (mime != null && (mime is! String || !RegExp(r'^[\w.+-]+/[\w.+-]+$').hasMatch(mime))) throw ModelError(400, 'mime_type must look like image/png');
    final size = stored?.call(hash);
    if (size == null) throw ModelError(400, 'Upload the file first, to /v1/blobs/$hash');
    return (name: name.trim(), mime: (mime as String?) ?? 'application/octet-stream', size: size, hash: hash);
  }

  /// Writes a comment; with `attachment` it holds that file. [hasFile] gives the size of a file this person uploaded.
  Map<String, Object?> createComment(Map<String, Object?> body, {int? Function(String hash)? hasFile}) {
    final task = body['task_id'];
    if (task is! String || !taskExists(task)) throw ModelError(404, 'The task does not exist');
    final text = body['content'] ?? body['body'];
    if (text is! String || text.trim().isEmpty) throw ModelError(400, 'A comment cannot be empty');
    if (text.length > 20000) throw ModelError(400, 'Comments are limited to 20000 characters');
    final file = _checkAttachment(body['attachment'], hasFile);
    final id = newId(), fileId = newId();
    final stamp = _nowSec;
    _save([
      FieldEdit('comments', id, presentColumn, true),
      FieldEdit('comments', id, 'task_id', task),
      FieldEdit('comments', id, 'body', text.trim()),
      FieldEdit('comments', id, 'author_id', userId),
      FieldEdit('comments', id, 'created_at', stamp),
      FieldEdit('comments', id, 'updated_at', stamp),
      if (file != null) ...[
        FieldEdit('attachments', fileId, presentColumn, true),
        FieldEdit('attachments', fileId, 'comment_id', id),
        FieldEdit('attachments', fileId, 'file_name', file.name),
        FieldEdit('attachments', fileId, 'mime_type', file.mime),
        FieldEdit('attachments', fileId, 'size_bytes', file.size),
        FieldEdit('attachments', fileId, 'hash', file.hash),
        FieldEdit('attachments', fileId, 'created_at', stamp),
        FieldEdit('attachments', fileId, 'updated_at', stamp),
      ],
    ]);
    reload();
    return comments(task).firstWhere((c) => c['id'] == id);
  }

  void deleteComment(String id) {
    final c = _row('comments', id);
    if (!_live(c)) throw ModelError(404, 'No such comment');
    final stamp = _nowSec;
    _save([
      FieldEdit('comments', id, 'deleted_at', stamp),
      FieldEdit('comments', id, 'updated_at', stamp),
      for (final e in table('attachments').entries)
        if (_live(e.value) && e.value['comment_id'] == id) ...[FieldEdit('attachments', e.key, 'deleted_at', stamp), FieldEdit('attachments', e.key, 'updated_at', stamp)],
    ]);
    reload();
  }

  // ---------------------------------------------------------------------------
  // Filters
  // ---------------------------------------------------------------------------

  String _query(Object? v) {
    if (v is! String || v.trim().isEmpty) throw ModelError(400, 'A filter needs a query, like today | overdue');
    if (v.length > 2000) throw ModelError(400, 'The query is too long');
    try {
      parseFilter(v, _filterEnv(now, 1));
    } on FilterException catch (e) {
      throw ModelError(400, e.message);
    }
    return v.trim();
  }

  Map<String, Object?> createFilter(Map<String, Object?> body) {
    final name = _name(body['name'], 'filter');
    final query = _query(body['query']);
    final color = body['color'] ?? 0xFF4180FF;
    if (color is! int) throw ModelError(400, 'color must be a number such as 0xFF4180FF');
    final options = body['view_options'] == null ? null : _checkViewOptions(body['view_options']);
    final id = newId();
    final stamp = _nowSec;
    _save([
      FieldEdit('filters', id, presentColumn, true),
      FieldEdit('filters', id, 'name', name),
      FieldEdit('filters', id, 'query', query),
      FieldEdit('filters', id, 'color', color),
      FieldEdit('filters', id, 'is_favorite', body['is_favorite'] == true ? 1 : 0),
      FieldEdit('filters', id, 'sort_order', _nextOrder('filters', (_) => true)),
      if (options != null) FieldEdit('filters', id, 'view_options', options),
      FieldEdit('filters', id, 'created_at', stamp),
      FieldEdit('filters', id, 'updated_at', stamp),
    ]);
    reload();
    return _filterView(id);
  }

  Map<String, Object?> updateFilter(String id, Map<String, Object?> body) {
    final f = _row('filters', id);
    if (!_live(f)) throw ModelError(404, 'No such filter');
    if (body.containsKey('color') && body['color'] is! int) throw ModelError(400, 'color must be a number');
    final edits = <FieldEdit>[
      if (body.containsKey('name')) FieldEdit('filters', id, 'name', _name(body['name'], 'filter')),
      if (body.containsKey('query')) FieldEdit('filters', id, 'query', _query(body['query'])),
      if (body.containsKey('color')) FieldEdit('filters', id, 'color', body['color']),
      if (body.containsKey('is_favorite')) FieldEdit('filters', id, 'is_favorite', body['is_favorite'] == true ? 1 : 0),
      if (body.containsKey('view_options')) FieldEdit('filters', id, 'view_options', _checkViewOptions(body['view_options'])),
    ]..removeWhere((e) => f![e.col] == e.value);
    if (edits.isNotEmpty) {
      _save([...edits, FieldEdit('filters', id, 'updated_at', _nowSec)]);
      reload();
    }
    return _filterView(id);
  }

  void deleteFilter(String id) {
    if (!_live(_row('filters', id))) throw ModelError(404, 'No such filter');
    final stamp = _nowSec;
    _save([FieldEdit('filters', id, 'deleted_at', stamp), FieldEdit('filters', id, 'updated_at', stamp)]);
    reload();
  }

  // ---------------------------------------------------------------------------
  // Quick Add, for the incoming webhook
  // ---------------------------------------------------------------------------

  /// Where a parsed line puts the task: the project it names (else [defaultProject]) and, inside it, the section it
  /// names. `known` says whether a typed name matched something.
  ({String project, String? section, bool projectKnown, bool sectionKnown}) _place(QuickAddResult parsed, String defaultProject) {
    var project = defaultProject;
    var projectKnown = true;
    if (parsed.projectName != null) {
      projectKnown = false;
      final typed = normaliseName(parsed.projectName!);
      if (typed == normaliseName('Inbox')) {
        project = inboxId;
        projectKnown = true;
      }
      for (final e in table('projects').entries) {
        if (_live(e.value) && normaliseName(e.value['name'] as String) == typed) {
          project = e.key;
          projectKnown = true;
        }
      }
    }
    String? section;
    var sectionKnown = true;
    if (parsed.sectionName != null) {
      sectionKnown = false;
      final typed = normaliseName(parsed.sectionName!);
      for (final e in table('sections').entries) {
        if (_live(e.value) && e.value['project_id'] == project && normaliseName(e.value['name'] as String) == typed) {
          section = e.key;
          sectionKnown = true;
        }
      }
    }
    return (project: project, section: section, projectKnown: projectKnown, sectionKnown: sectionKnown);
  }

  /// Reads a Quick Add line. In a shared project `+name` means one of its members.
  ({QuickAddResult parsed, ({String project, String? section, bool projectKnown, bool sectionKnown}) place, ShareMember? assignee}) _readLine(
      String text, String projectId, DateTime today) {
    var parsed = parseQuickAdd(text, today);
    final place = _place(parsed, projectId);
    final share = place.projectKnown ? store.shares.infoFor(userId).where((s) => s.projectId == place.project).firstOrNull : null;
    if (share == null) return (parsed: parsed, place: place, assignee: null);
    parsed = parseQuickAdd(text, today, memberNames: [for (final m in share.members) m.name]);
    return (parsed: parsed, place: _place(parsed, projectId), assignee: share.members.where((m) => m.name == parsed.assigneeName).firstOrNull);
  }

  /// What a Quick Add line means, without saving anything: for the live preview while typing. [tokens] give the
  /// position of each recognised word in [text] (kind, start, end) so it can be highlighted.
  Map<String, Object?> quickAddPreview(String text, {String projectId = inboxId, DateTime? today}) {
    final (:parsed, :place, :assignee) = _readLine(text, projectId, today ?? now);
    String? name(String table, String? id) => id == null ? null : (id == inboxId ? 'Inbox' : this.table(table)[id]?['name'] as String?);
    return {
      'title': parsed.title.trim(),
      'priority': parsed.priority,
      'due': parsed.due == null ? null : {'date': formatDate(parsed.due!), 'time': parsed.dueTime == null ? null : formatTime(parsed.dueTime!), 'recurrence': parsed.recurrence?.text},
      'deadline': parsed.deadline == null ? null : formatDate(parsed.deadline!),
      'labels': parsed.labels,
      'reminders': [for (final r in parsed.reminders) r.encode()],
      'location': parsed.place == null ? null : _linkLocation(parsed.place!),
      'project': {'id': place.project, 'name': name('projects', place.project), 'typed': parsed.projectName, 'known': place.projectKnown},
      'section': parsed.sectionName == null ? null : {'id': place.section, 'name': name('sections', place.section), 'typed': parsed.sectionName, 'known': place.sectionKnown},
      'assignee': assignee == null ? null : {'id': assignee.userId, 'name': assignee.name},
      'repeat_error': parsed.repeatError,
      'tokens': [for (final t in parsed.tokens) {'kind': t.kind.name, 'start': t.start, 'end': t.end}],
    };
  }

  Map<String, Object?> _linkLocation(MapLink at) =>
      {'name': at.label, 'lat': at.latitude, 'lng': at.longitude, 'radius_m': defaultLinkRadiusMeters, 'trigger': 'enter'};

  /// Makes a task from a Quick Add line (`Buy milk tomorrow p1 %errands`),
  /// in [projectId] unless the line names one. Dates are worked out as of
  /// [today], which the caller chooses (the server's own clock is UTC). [extra] fields, as [createTask] takes them, win
  /// over what the line says.
  Map<String, Object?> taskFromText(String text, {String projectId = inboxId, DateTime? today, Map<String, Object?> extra = const {}}) {
    final (:parsed, :place, :assignee) = _readLine(text.trim(), projectId, today ?? now);
    if (parsed.title.isEmpty) throw ModelError(400, 'The text has no title');
    final body = <String, Object?>{
      'title': parsed.title,
      'project_id': place.project,
      if (place.section != null) 'section_id': place.section,
      if (assignee != null) 'assignee_id': assignee.userId,
      if (parsed.priority != null) 'priority': parsed.priority,
      if (parsed.due != null) 'due_date': formatDate(parsed.due!),
      if (parsed.dueTime != null && parsed.due != null) 'due_time': formatTime(parsed.dueTime!),
      if (parsed.recurrence != null && parsed.due != null) 'recurrence': parsed.recurrence!.text,
      if (parsed.deadline != null) 'deadline': formatDate(parsed.deadline!),
      if (parsed.labels.isNotEmpty) 'labels': parsed.labels,
      if (parsed.reminders.isNotEmpty) 'reminders': [for (final r in parsed.reminders) r.encode()],
      // Without a radius, so a place that is saved already keeps its own.
      if (parsed.place != null) 'location': _linkLocation(parsed.place!)..remove('radius_m'),
      ...extra,
    };
    return createTask(body);
  }
}
