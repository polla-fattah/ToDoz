import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:taskflow_server/api.dart';
import 'package:taskflow_server/blobs.dart';
import 'package:taskflow_server/store.dart';
import 'package:test/test.dart';

/// What the web page needs to do everything the apps do: filters, view options, nested projects, sharing, assignees and
/// files, over `/api/v1` and with the page's own sign-in.
void main() {
  late Store store;
  late Handler api;
  late Directory dir;
  late DateTime now;
  late Account alice, bob, carol;
  late String a, b;

  setUp(() async {
    now = DateTime.utc(2026, 10, 19, 9);
    dir = await Directory.systemTemp.createTemp('todoz_web');
    store = Store.open(':memory:', clock: () => now);
    api = buildApi(
      store,
      config: const ApiConfig(trustProxy: true, apiPerMinute: 100000),
      blobs: BlobStore(dir, maxBytes: 1000, quotaBytes: 2500),
      clock: () => now,
      log: (l) {
        if (l.contains('internal error')) print(l);
      },
    );
    alice = store.createUser('Alice');
    bob = store.createUser('Bob');
    carol = store.createUser('Carol');
    a = store.createApiToken(alice.id, 'Web browser 2026-10-19').token;
    b = store.createApiToken(bob.id, 'Web browser 2026-10-19').token;
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  Future<({int status, dynamic body})> call(String token, String method, String path, [Object? body]) async {
    final r = await api(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {'authorization': 'Bearer $token', 'x-forwarded-for': '1.2.3.4', if (body != null) 'content-type': 'application/json'},
      body: body == null ? null : (body is List<int> ? body : jsonEncode(body)),
    ));
    final bytes = await r.read().expand((x) => x).toList();
    final json = (r.headers['content-type'] ?? '').startsWith('application/json');
    return (status: r.statusCode, body: json ? jsonDecode(utf8.decode(bytes)) : bytes);
  }

  Future<dynamic> ok(String token, String method, String path, [Object? body]) async {
    final r = await call(token, method, path, body);
    expect(r.status, lessThan(300), reason: '$method $path: ${r.body}');
    return r.body;
  }

  Future<void> refused(int status, String message, Future<({int status, dynamic body})> reply) async {
    final r = await reply;
    expect(r.status, status, reason: '${r.body}');
    expect(r.body['message'], contains(message));
  }

  Future<String> project(String token, String name, [String? parent]) async =>
      (await ok(token, 'POST', '/api/v1/projects', {'name': name, 'parent_id': ?parent}))['id'] as String;
  Future<String> task(String token, String title, [Map<String, Object?> more = const {}]) async =>
      (await ok(token, 'POST', '/api/v1/tasks', {'title': title, ...more}))['id'] as String;

  /// Alice shares a new project with Bob as [role]; returns its id.
  Future<String> share(String role) async {
    final p = await project(a, 'Home');
    final code = (await ok(a, 'POST', '/v1/projects/$p/invites', {'role': role}))['code'];
    expect((await ok(b, 'POST', '/v1/invites/redeem', {'code': code}))['projectId'], p);
    return p;
  }

  group('filters', () {
    test('are made, changed, listed in order and deleted', () async {
      final f = await ok(a, 'POST', '/api/v1/filters', {'name': ' Urgent ', 'query': 'p1 & today', 'color': 0xFFB8255F});
      expect((f['name'], f['query'], f['color'], f['is_favorite'], f['order'], f['view_options']), ('Urgent', 'p1 & today', 0xFFB8255F, false, 0, null));
      await ok(a, 'POST', '/api/v1/filters', {'name': 'Late', 'query': 'overdue'});
      final changed = await ok(a, 'POST', '/api/v1/filters/${f['id']}', {
        'name': 'Hot',
        'is_favorite': true,
        'view_options': {'layout': 'board', 'group': 'priority'},
      });
      expect((changed['name'], changed['is_favorite'], changed['view_options']['layout'], changed['view_options']['group'], changed['view_options']['sort']), ('Hot', true, 'board', 'priority', 'manual'));
      expect([for (final x in (await ok(a, 'GET', '/api/v1/filters'))['filters']) x['order']], [0, 1]);
      await ok(a, 'DELETE', '/api/v1/filters/${f['id']}');
      expect([for (final x in (await ok(a, 'GET', '/api/v1/filters'))['filters']) x['name']], ['Late']);
      expect((await ok(b, 'GET', '/api/v1/filters'))['filters'], isEmpty);
    });

    test('say what is wrong with a query, and are not saved with one', () async {
      await refused(400, 'needs a name', call(a, 'POST', '/api/v1/filters', {'query': 'today'}));
      await refused(400, 'needs a query', call(a, 'POST', '/api/v1/filters', {'name': 'x', 'query': ' '}));
      expect((await call(a, 'POST', '/api/v1/filters', {'name': 'x', 'query': '#Nowhere'})).status, 400);
      expect((await call(a, 'POST', '/api/v1/filters/nope', {'name': 'x'})).status, 404);
      final r = await ok(a, 'POST', '/api/v1/filters/run', {'query': 'today & (p1'});
      expect(r['error']['message'], isNotEmpty);
      expect(r['error']['start'], isA<int>());
    });

    test('find open tasks, one list for each part between commas, as of the caller\'s own day', () async {
      final late = await task(a, 'Late', {'due_date': '2026-10-19', 'priority': 1});
      final next = await task(a, 'Next', {'due_date': '2026-10-20'});
      final done = await task(a, 'Done', {'due_date': '2026-10-20'});
      await ok(a, 'POST', '/api/v1/tasks/$done/close', {});
      final r = await ok(a, 'POST', '/api/v1/filters/run', {'query': 'p1 & overdue, today', 'today': '2026-10-20T01:00'});
      expect(r['lists'], [
        {'query': 'p1 & overdue', 'task_ids': [late]},
        {'query': 'today', 'task_ids': [next]},
      ]);
      expect((await call(a, 'POST', '/api/v1/filters/run', {'query': 'today', 'today': 'soon'})).status, 400);
    });
  });

  group('projects', () {
    test('move inside each other, at most three deep and never into themselves', () async {
      final top = await project(a, 'Top'), mid = await project(a, 'Mid', top), low = await project(a, 'Low', mid);
      final other = await project(a, 'Other');
      await refused(400, 'at most 3', call(a, 'POST', '/api/v1/projects/$other', {'parent_id': low}));
      await refused(400, 'itself', call(a, 'POST', '/api/v1/projects/$top', {'parent_id': low}));
      await refused(400, 'at most 3', call(a, 'POST', '/api/v1/projects/$mid', {'parent_id': (await ok(a, 'POST', '/api/v1/projects/$other', {'parent_id': top}))['id']}));
      await refused(400, 'Inbox', call(a, 'POST', '/api/v1/projects/$other', {'parent_id': 'inbox'}));
      expect((await ok(a, 'POST', '/api/v1/projects/$low', {'parent_id': null}))['parent_id'], isNull);
    });

    test('move up one level when the project around them is deleted', () async {
      final top = await project(a, 'Top'), mid = await project(a, 'Mid', top), low = await project(a, 'Low', mid);
      await ok(a, 'DELETE', '/api/v1/projects/$mid');
      expect((await ok(a, 'GET', '/api/v1/projects/$low'))['parent_id'], top);
    });

    test('remember how they are shown, the Inbox too', () async {
      final p = await project(a, 'Work');
      expect((await ok(a, 'GET', '/api/v1/projects/$p'))['view_options'], isNull);
      final v = (await ok(a, 'POST', '/api/v1/projects/$p', {'view_options': {'group': 'date', 'sort': 'priority', 'showSubtasks': false}}))['view_options'];
      expect(v, {'layout': 'list', 'group': 'date', 'sort': 'priority', 'showCompleted': false, 'showSubtasks': false, 'showDetails': true});
      await refused(400, 'sort must be one of', call(a, 'POST', '/api/v1/projects/$p', {'view_options': {'sort': 'size'}}));
      expect((await ok(a, 'POST', '/api/v1/projects/inbox', {'view_options': {'layout': 'board'}}))['view_options']['layout'], 'board');
      expect((await call(a, 'POST', '/api/v1/projects/inbox', {'name': 'x'})).status, 400);
    });
  });

  group('sharing from the web page', () {
    test('invite, join, change a role, and leave', () async {
      final p = await share('member');
      final mine = await ok(b, 'GET', '/v1/shares');
      expect(mine['me'], bob.id);
      expect((mine['shares'].single['projectId'], mine['shares'].single['myRole']), (p, 'member'));
      await ok(a, 'POST', '/v1/projects/$p/members/${bob.id}', {'role': 'viewer'});
      expect((await ok(b, 'GET', '/v1/shares'))['shares'].single['myRole'], 'viewer');
      await ok(b, 'DELETE', '/v1/projects/$p/members/me');
      expect((await ok(a, 'GET', '/v1/shares'))['shares'], isEmpty);
    });

    test('is not open to tokens made for scripts, nor writing to read-only ones', () async {
      final p = await project(a, 'Home');
      final script = store.createApiToken(alice.id, 'My script').token, reader = store.createApiToken(alice.id, 'Web browser', readOnly: true).token;
      await refused(403, 'Sharing is managed', call(script, 'POST', '/v1/projects/$p/invites', {'role': 'member'}));
      expect((await call(script, 'GET', '/v1/shares')).status, 200);
      expect((await call(reader, 'POST', '/v1/projects/$p/invites', {'role': 'member'})).status, 403);
      expect((await call('tf_${'x' * 40}', 'GET', '/v1/shares')).status, 401);
    });

    test('a viewer is told no, but keeps their own favourites, labels and reminders', () async {
      final p = await share('viewer');
      final t = await task(a, 'Paint', {'project_id': p, 'due_date': '2026-10-22'});
      await refused(403, 'only look', call(b, 'POST', '/api/v1/tasks/$t', {'title': 'No'}));
      await refused(403, 'only look', call(b, 'POST', '/api/v1/tasks/$t/close', {}));
      await refused(403, 'only look', call(b, 'DELETE', '/api/v1/tasks/$t'));
      await refused(403, 'only look', call(b, 'POST', '/api/v1/tasks', {'title': 'New', 'project_id': p}));
      await refused(403, 'only look', call(b, 'POST', '/api/v1/comments', {'task_id': t, 'content': 'hi'}));
      final own = await task(b, 'Mine');
      await refused(403, 'only look', call(b, 'POST', '/api/v1/tasks/$own', {'project_id': p}));
      await ok(b, 'POST', '/api/v1/projects/$p', {'is_favorite': true, 'view_options': {'layout': 'board'}});
      final v = await ok(b, 'POST', '/api/v1/tasks/$t', {'labels': ['mine'], 'reminders': ['30m'], 'alert_mode': 'alarm'});
      expect([v['labels'], v['reminders'], v['alert_mode']], [['mine'], ['30m'], 'alarm']);
      expect((await ok(a, 'GET', '/api/v1/tasks/$t'))['alert_mode'], 'notification');
    });

    test('a member changes tasks but not the project or its sections', () async {
      final p = await share('member');
      await task(b, 'Ours', {'project_id': p});
      expect((await ok(a, 'GET', '/api/v1/tasks'))['tasks'].single['title'], 'Ours');
      await refused(403, 'owner or admin', call(b, 'POST', '/api/v1/projects/$p', {'name': 'Bobs'}));
      await refused(403, 'owner or admin', call(b, 'DELETE', '/api/v1/projects/$p'));
      await refused(403, 'owner or admin', call(b, 'POST', '/api/v1/sections', {'project_id': p, 'name': 'x'}));
    });
  });

  group('assignees', () {
    test('are members of the project, and everyone sees who gave the task', () async {
      final p = await share('member');
      final t = await task(a, 'Paint', {'project_id': p, 'assignee_id': bob.id});
      final v = await ok(b, 'GET', '/api/v1/tasks/$t');
      expect((v['assignee_id'], v['assigned_by']), (bob.id, alice.id));
      await refused(400, 'not in this project', call(a, 'POST', '/api/v1/tasks/$t', {'assignee_id': carol.id}));
      final none = await ok(a, 'POST', '/api/v1/tasks/$t', {'assignee_id': null});
      expect((none['assignee_id'], none['assigned_by']), (null, null));
      await refused(400, 'not in this project', call(a, 'POST', '/api/v1/tasks', {'title': 'x', 'assignee_id': bob.id}));
      await ok(a, 'POST', '/api/v1/tasks/$t', {'assignee_id': bob.id});
      final found = await ok(b, 'POST', '/api/v1/filters/run', {'query': 'assigned to: me'});
      expect(found['lists'].single['task_ids'], [t]);
    });

    test('lose a task that moves to a project they are not in', () async {
      final p = await share('member');
      final t = await task(a, 'Paint', {'project_id': p, 'assignee_id': bob.id});
      final sub = await task(a, 'Buy paint', {'parent_id': t, 'assignee_id': bob.id});
      final moved = await ok(a, 'POST', '/api/v1/tasks/$t', {'project_id': 'inbox'});
      expect((moved['assignee_id'], moved['assigned_by']), (null, null));
      expect((await ok(a, 'GET', '/api/v1/tasks/$sub'))['assignee_id'], isNull);
    });

    test('can be typed in Quick Add as +name', () async {
      final p = await share('member');
      final seen = await ok(a, 'POST', '/api/v1/quick-add/parse', {'text': 'Paint +Bob', 'project_id': p});
      expect([seen['title'], seen['assignee']], ['Paint', {'id': bob.id, 'name': 'Bob'}]);
      final made = await ok(a, 'POST', '/api/v1/quick-add', {'text': 'Paint #Home +Bob'});
      expect((made['title'], made['project_id'], made['assignee_id']), ('Paint', p, bob.id));
      expect((await ok(a, 'POST', '/api/v1/quick-add', {'text': 'Sum 2 +Bob'}))['title'], 'Sum 2 +Bob', reason: 'outside a shared project + means nothing');
    });
  });

  group('files', () {
    final bytes = List<int>.generate(700, (i) => i % 256);
    final hash = sha256.convert(bytes).toString();
    Map<String, Object?> file([String name = 'plan.png']) => {'file_name': name, 'mime_type': 'image/png', 'hash': hash};

    test('are uploaded, held by a comment, read back, and go with the comment', () async {
      final t = await task(a, 'Paint');
      await refused(400, 'Upload the file first', call(a, 'POST', '/api/v1/comments', {'task_id': t, 'content': 'x', 'attachment': file()}));
      await ok(a, 'PUT', '/v1/blobs/$hash', bytes);
      await refused(400, 'attachment must be', call(a, 'POST', '/api/v1/comments', {'task_id': t, 'content': 'x', 'attachment': {'hash': hash}}));
      final c = await ok(a, 'POST', '/api/v1/comments', {'task_id': t, 'content': 'plan.png', 'attachment': file()});
      expect(c['author_id'], alice.id);
      final f = c['attachments'].single;
      expect((f['file_name'], f['mime_type'], f['size_bytes'], f['hash']), ('plan.png', 'image/png', 700, hash));
      expect(await ok(a, 'GET', '/v1/blobs/$hash'), bytes);
      await ok(a, 'DELETE', '/api/v1/comments/${c['id']}');
      expect((await ok(a, 'GET', '/api/v1/comments?task_id=$t'))['comments'], isEmpty);
      expect(store.snapshot(alice.id)['attachments']!.values.single['deleted_at'], isNotNull, reason: 'the apps drop the file too');
    });

    test('of a shared project can be read by its members and by nobody else', () async {
      final p = await share('viewer');
      final t = await task(a, 'Paint', {'project_id': p});
      await ok(a, 'PUT', '/v1/blobs/$hash', bytes);
      expect((await call(b, 'GET', '/v1/blobs/$hash')).status, 404, reason: 'not attached to anything Bob can see');
      await ok(a, 'POST', '/api/v1/comments', {'task_id': t, 'content': 'plan.png', 'attachment': file()});
      expect(await ok(b, 'GET', '/v1/blobs/$hash'), bytes);
      expect((await call(store.createApiToken(carol.id, 'Web browser').token, 'GET', '/v1/blobs/$hash')).status, 404);
      await ok(a, 'DELETE', '/v1/projects/$p/members/${bob.id}');
      expect((await call(b, 'GET', '/v1/blobs/$hash')).status, 404, reason: 'Bob is out of the project');
    });

    test('a read-only token reads but does not upload', () async {
      final reader = store.createApiToken(alice.id, 'Reader', readOnly: true).token;
      await refused(403, 'only read', call(reader, 'PUT', '/v1/blobs/$hash', bytes));
      expect((await call(reader, 'GET', '/v1/blobs/$hash')).status, 404);
    });
  });
}
