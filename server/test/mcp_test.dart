import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:taskflow_server/api.dart';
import 'package:taskflow_server/store.dart';
import 'package:test/test.dart';

class Reply {
  Reply(this.status, this.headers, this.text);
  final int status;
  final Map<String, String> headers;
  final String text;
  dynamic get json => jsonDecode(text);
}

/// The remote MCP server at /mcp: what Claude, ChatGPT and Gemini talk to.
void main() {
  late Store store;
  late Handler api;
  late DateTime now;
  late Account alice;
  late Account bob;
  late List<String> logs;

  setUp(() {
    now = DateTime.utc(2026, 10, 19, 9);
    store = Store.open(':memory:', clock: () => now);
    logs = [];
    api = buildApi(store, config: const ApiConfig(trustProxy: true, apiPerMinute: 100000), clock: () => now, log: logs.add);
    alice = store.createUser('Alice');
    bob = store.createUser('Bob');
  });
  tearDown(() => store.close());

  String tokenFor(Account a, {bool readOnly = false}) => store.createApiToken(a.id, 'Claude connector', readOnly: readOnly).token;

  Future<Reply> post(String path, Object? body, {String? token, String ip = '1.2.3.4', String type = 'application/json'}) async {
    final response = await api(Request(
      'POST',
      Uri.parse('http://localhost$path'),
      headers: {'x-forwarded-for': ip, 'content-type': type, 'authorization': ?(token == null ? null : 'Bearer $token')},
      body: body is String ? body : jsonEncode(body),
    ));
    return Reply(response.statusCode, response.headers, await response.readAsString());
  }

  Map<String, Object?> rpc(String method, [Map<String, Object?>? params, int id = 1]) => {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': ?params};

  Future<Map<String, dynamic>> call(String token, String tool, [Map<String, Object?> args = const {}]) async {
    final r = await post('/mcp', rpc('tools/call', {'name': tool, 'arguments': args}), token: token);
    expect(r.status, 200, reason: r.text);
    return r.json['result'] as Map<String, dynamic>;
  }

  Object? payload(Map<String, dynamic> result) => jsonDecode((result['content'] as List).single['text'] as String);

  const readTools = ['parse_preview', 'list_projects', 'list_tasks', 'get_task', 'list_sections', 'list_labels', 'get_workspace_overview'];
  const writeTools = [
    'add_task', 'complete_task', 'reopen_task', 'update_task', 'delete_task', 'bulk_update_tasks', 'bulk_delete_tasks', //
    'create_project', 'update_project', 'delete_project', 'create_section', 'update_section', 'delete_section',
    'create_label', 'update_label', 'delete_label', //
    'bulk_create_tasks', 'bulk_complete_tasks', 'bulk_create_projects', 'bulk_create_labels',
  ];

  /// A tool call that must work; returns what it answered.
  Future<Map> run(String tok, String tool, [Map<String, Object?> args = const {}]) async {
    final r = await call(tok, tool, args);
    expect(r['isError'], isNull, reason: '$tool: ${r['content']}');
    return payload(r) as Map;
  }

  /// A tool call that must be refused; returns the message the assistant sees.
  Future<String> refused(String tok, String tool, Map<String, Object?> args) async {
    final r = await call(tok, tool, args);
    expect(r['isError'], true, reason: '$tool should have failed');
    return (r['content'] as List).single['text'] as String;
  }

  Future<Map> addTask(String tok, String text, [Map<String, Object?> extra = const {}]) async =>
      (await run(tok, 'add_task', {'text': text, 'local_now': '2026-10-19T09:00', ...extra}))['created'] as Map;

  Future<String> rest(String tok, String path, Map<String, Object?> body) async {
    final r = await post(path, body, token: tok);
    expect(r.status, 201, reason: '$path: ${r.text}');
    return r.json['id'] as String;
  }

  Future<List<Map>> listed(String tok, [Map<String, Object?> args = const {}]) async =>
      [for (final x in (await run(tok, 'list_tasks', {'local_now': '2026-10-19T09:00', ...args}))['tasks'] as List) x as Map];

  Future<List<String>> titles(String tok, [Map<String, Object?> args = const {}]) async => [for (final x in await listed(tok, args)) x['title'] as String];

  group('the handshake', () {
    test('initialize answers with the protocol version it shares, its name and the tools capability', () async {
      final t = tokenFor(alice);
      final r = await post('/mcp', rpc('initialize', {'protocolVersion': '2025-03-26', 'capabilities': {}, 'clientInfo': {'name': 'x', 'version': '1'}}), token: t);
      expect(r.status, 200);
      expect(r.headers['content-type'], startsWith('application/json'));
      final result = r.json['result'];
      expect(r.json['id'], 1);
      expect(result['protocolVersion'], '2025-03-26');
      expect(result['serverInfo']['name'], 'todoz');
      expect(result['capabilities'], containsPair('tools', isA<Map>()));
      expect(result['instructions'], contains('local_now'));
    });

    test('an unknown protocol version gets the newest one this server speaks', () async {
      final r = await post('/mcp', rpc('initialize', {'protocolVersion': '2099-01-01'}), token: tokenFor(alice));
      expect(r.json['result']['protocolVersion'], '2025-06-18');
    });

    test('a notification gets 202 and no body; ping answers; an unknown method is a JSON-RPC error', () async {
      final t = tokenFor(alice);
      final n = await post('/mcp', {'jsonrpc': '2.0', 'method': 'notifications/initialized'}, token: t);
      expect(n.status, 202);
      expect(n.text, isEmpty);
      expect((await post('/mcp', rpc('ping'), token: t)).json['result'], isEmpty);
      final bad = await post('/mcp', rpc('resources/list', null, 7), token: t);
      expect(bad.json['id'], 7);
      expect(bad.json['error']['code'], -32601);
    });

    test('a batch is answered in one array, leaving out the notifications', () async {
      final t = tokenFor(alice);
      final r = await post('/mcp', [rpc('ping', null, 1), {'jsonrpc': '2.0', 'method': 'notifications/initialized'}, rpc('tools/list', null, 2)], token: t);
      expect(r.status, 200);
      expect((r.json as List).map((e) => e['id']), [1, 2]);
      expect((await post('/mcp', [{'jsonrpc': '2.0', 'method': 'notifications/initialized'}], token: t)).status, 202);
    });

    test('bad JSON, a non-object and an empty batch are protocol errors, not crashes', () async {
      final t = tokenFor(alice);
      expect((await post('/mcp', '{nope', token: t)).json['error']['code'], -32700);
      expect((await post('/mcp', '5', token: t)).json['error']['code'], -32600);
      expect((await post('/mcp', '[]', token: t)).status, 400);
      expect((await post('/mcp', {'method': 'ping', 'id': 1}, token: t)).json['error']['code'], -32600, reason: 'jsonrpc is required');
    });

    test('GET and DELETE are refused politely (no stream of its own), and a huge body is refused', () async {
      for (final method in ['GET', 'DELETE']) {
        final r = await api(Request(method, Uri.parse('http://localhost/mcp'), headers: {'x-forwarded-for': '1.2.3.4'}));
        expect(r.statusCode, 405);
        expect(r.headers['allow'], 'POST');
      }
      final big = await post('/mcp', jsonEncode(rpc('ping', {'pad': 'x' * 300000})), token: tokenFor(alice));
      expect(big.status, 413);
    });
  });

  group('who may call it', () {
    test('no token, a wrong token and a device token are all refused with 401', () async {
      expect((await post('/mcp', rpc('ping'))).status, 401);
      expect((await post('/mcp', rpc('ping'), token: 'tf_${'a' * 30}')).status, 401);
      final device = store.createInvite(alice.id);
      expect((await post('/mcp', rpc('ping'), token: device)).status, 401);
    });

    test('the token can be in the address instead, for apps that cannot send a header', () async {
      final t = tokenFor(alice);
      final r = await post('/mcp/$t', rpc('tools/list'));
      expect(r.status, 200);
      expect(r.json['result']['tools'], isNotEmpty);
      expect((await post('/mcp/tf_${'b' * 30}', rpc('ping'))).status, 401);
      expect((await post('/mcp/not-a-token', rpc('ping'))).status, 401);
    });

    test('the secret address is never written to the log', () async {
      final t = tokenFor(alice);
      await post('/mcp/$t', rpc('ping'));
      await post('/mcp/tf_${'z' * 30}', rpc('ping'));
      expect(logs, isNotEmpty);
      expect(logs.where((l) => l.contains(t) || l.contains('z' * 30)), isEmpty);
      expect(logs.where((l) => l.contains('/mcp/...')), isNotEmpty);
    });

    test('guessing secret addresses is limited per caller address', () async {
      var last = 0;
      for (var i = 0; i < 25; i++) {
        last = (await post('/mcp/tf_${'q${i.toString().padLeft(2, '0')}' * 10}', rpc('ping'), ip: '6.6.6.6')).status;
      }
      expect(last, 429);
      expect((await post('/mcp/${tokenFor(alice)}', rpc('ping'), ip: '7.7.7.7')).status, 200, reason: 'another address is not affected');
    });

    test('a revoked token stops working', () async {
      final made = store.createApiToken(alice.id, 'Claude connector');
      expect((await post('/mcp', rpc('ping'), token: made.token)).status, 200);
      store.revokeApiToken(alice.id, made.id);
      expect((await post('/mcp', rpc('ping'), token: made.token)).status, 401);
    });
  });

  group('the tools', () {
    late String t;
    setUp(() => t = tokenFor(alice));

    test('lists every tool with a schema; a read-only token sees only the ones that read, and the hints are honest', () async {
      final all = (await post('/mcp', rpc('tools/list'), token: t)).json['result']['tools'] as List;
      expect(all.map((e) => e['name']), unorderedEquals([...readTools, ...writeTools]));
      for (final tool in all) {
        expect(tool['inputSchema']['type'], 'object');
        expect(tool['description'], isNotEmpty);
      }
      final ro = (await post('/mcp', rpc('tools/list'), token: tokenFor(alice, readOnly: true))).json['result']['tools'] as List;
      expect(ro.map((e) => e['name']), unorderedEquals(readTools));
      for (final tool in all) {
        final name = tool['name'] as String;
        final hints = tool['annotations'] as Map;
        expect(hints['readOnlyHint'], readTools.contains(name), reason: name);
        expect(hints['destructiveHint'], name.startsWith('delete_') || name.startsWith('bulk_delete'), reason: name);
      }
    });

    test('add_task reads the Quick Add line, in the owner\'s time when local_now is given', () async {
      final r = await call(t, 'add_task', {'text': 'Call mum tomorrow 17:00 p1 %family', 'local_now': '2026-10-19T23:30'});
      expect(r['isError'], isNull);
      final created = (payload(r) as Map)['created'] as Map;
      expect(created['title'], 'Call mum');
      expect(created['priority'], 1);
      expect(created['due'], {'date': '2026-10-20', 'time': '17:00', 'recurrence': null});
      expect(created['labels'], ['family']);
      expect(created['project_id'], 'inbox');
    });

    test('add_task takes a project by name or id, and says which exist when it is wrong', () async {
      final p = (await post('/api/v1/projects', {'name': 'Research'}, token: t)).json['id'] as String;
      expect(((payload(await call(t, 'add_task', {'text': 'Read paper', 'project': 'research'})) as Map)['created'] as Map)['project_id'], p);
      expect(((payload(await call(t, 'add_task', {'text': 'Read more', 'project': p})) as Map)['created'] as Map)['project_id'], p);
      final bad = await call(t, 'add_task', {'text': 'x', 'project': 'Nowhere'});
      expect(bad['isError'], true);
      expect((bad['content'] as List).single['text'], allOf(contains('No project called "Nowhere"'), contains('Research')));
    });

    test('what the tool adds is on the REST API and the other way round, for that owner only', () async {
      await call(t, 'add_task', {'text': 'From the assistant'});
      await post('/api/v1/tasks', {'title': 'From a script'}, token: t);
      final tasks = (payload(await call(t, 'list_tasks')) as Map)['tasks'] as List;
      expect(tasks.map((e) => e['title']), containsAll(['From the assistant', 'From a script']));
      final bobs = (payload(await call(tokenFor(bob), 'list_tasks')) as Map)['count'];
      expect(bobs, 0);
    });

    test('list_tasks filters by date and label, and refuses a badly written date', () async {
      await call(t, 'add_task', {'text': 'Pay rent 2026-10-25 %money'});
      await call(t, 'add_task', {'text': 'Tidy desk'});
      final byDate = payload(await call(t, 'list_tasks', {'due_date': '2026-10-25'})) as Map;
      expect((byDate['tasks'] as List).map((e) => e['title']), ['Pay rent']);
      final byLabel = payload(await call(t, 'list_tasks', {'label': 'money'})) as Map;
      expect(byLabel['count'], 1);
      final bad = await call(t, 'list_tasks', {'due_date': 'tomorrow'});
      expect(bad['isError'], true);
    });

    test('list_projects leaves out archived ones and includes the Inbox', () async {
      await post('/api/v1/projects', {'name': 'Home'}, token: t);
      final old = (await post('/api/v1/projects', {'name': 'Old'}, token: t)).json['id'];
      await post('/api/v1/projects/$old', {'is_archived': true}, token: t);
      final names = ((payload(await call(t, 'list_projects')) as Map)['projects'] as List).map((e) => e['name']);
      expect(names, containsAll(['Inbox', 'Home']));
      expect(names, isNot(contains('Old')));
    });

    test('parse_preview saves nothing', () async {
      final r = payload(await call(t, 'parse_preview', {'text': 'Plan trip tomorrow p2 %travel', 'local_now': '2026-10-19T09:00'})) as Map;
      expect(r, isNot(contains('tokens')));
      expect(jsonEncode(r), contains('Plan trip'));
      expect((payload(await call(t, 'list_tasks')) as Map)['count'], 0);
    });

    test('complete_task closes a task; an unknown id is a tool error, not a crash', () async {
      final id = (((payload(await call(t, 'add_task', {'text': 'Water plants'})) as Map)['created']) as Map)['id'];
      final done = payload(await call(t, 'complete_task', {'task_id': id})) as Map;
      expect(done['completed']['is_completed'], true);
      expect((payload(await call(t, 'list_tasks')) as Map)['count'], 0);
      final missing = await call(t, 'complete_task', {'task_id': 'nope'});
      expect(missing['isError'], true);
      expect((missing['content'] as List).single['text'], contains('No such task'));
    });

    test('a read-only token can look but add and complete come back as a tool error that says what to do', () async {
      final ro = tokenFor(alice, readOnly: true);
      expect((payload(await call(ro, 'list_projects')) as Map)['projects'], isNotEmpty);
      final r = await call(ro, 'add_task', {'text': 'Nope'});
      expect(r['isError'], true);
      expect((r['content'] as List).single['text'], contains('read-only'));
      expect((await call(ro, 'complete_task', {'task_id': 'x'}))['isError'], true);
      expect((payload(await call(t, 'list_tasks')) as Map)['count'], 0);
    });

    test('wrong arguments are tool errors with a plain message', () async {
      for (final args in [
        <String, Object?>{},
        {'text': ''},
        {'text': 5},
        {'text': 'x' * 2001},
        {'text': 'x', 'local_now': 'soon'},
      ]) {
        final r = await call(t, 'add_task', args);
        expect(r['isError'], true, reason: '$args');
      }
      final unknown = await post('/mcp', rpc('tools/call', {'name': 'delete_everything'}), token: t);
      expect(unknown.json['error']['code'], -32602);
    });

    test('the change shows under the assistant\'s own source, so the apps pick it up at their next sync', () async {
      await call(t, 'add_task', {'text': 'Shows on the phone'});
      final fields = store.exportAll(alice.id);
      expect(fields.where((f) => f.table == 'tasks' && f.value == 'Shows on the phone'), isNotEmpty);
    });
  });

  group('answers an assistant can read', () {
    late String t;
    setUp(() => t = tokenFor(alice));

    test('tasks come back with project, section and label names and with times, not only ids', () async {
      final proj = await rest(t, '/api/v1/projects', {'name': 'Research'});
      final sec = await rest(t, '/api/v1/sections', {'project_id': proj, 'name': 'Reading'});
      await rest(t, '/api/v1/tasks', {'title': 'Read paper', 'project_id': proj, 'section_id': sec, 'labels': ['uni']});
      await addTask(t, 'Loose end');
      final byTitle = {for (final x in await listed(t)) x['title']: x};
      final paper = byTitle['Read paper']!;
      expect(paper['project_id'], proj);
      expect(paper['project_name'], 'Research');
      expect(paper['section_name'], 'Reading');
      expect(paper['labels'], ['uni']);
      expect(paper['is_completed'], false);
      expect(paper['created_at'], startsWith('2026-10-19T09:00'));
      expect(paper['updated_at'], startsWith('2026-10-19T09:00'));
      expect(byTitle['Loose end']!['project_name'], 'Inbox');
    });

    test('a finished task says when, and add_task answers in the same rich shape', () async {
      final created = await addTask(t, 'Water plants');
      expect(created['project_name'], 'Inbox');
      expect(created['is_completed'], false);
      now = DateTime.utc(2026, 10, 19, 11, 30);
      final done = (await run(t, 'complete_task', {'task_id': created['id']}))['completed'] as Map;
      expect(done['is_completed'], true);
      expect(done['completed_at'], startsWith('2026-10-19T11:30'));
    });

    test('get_task gives everything about one task: notes, repeat, subtasks, comments, labels, names and times', () async {
      final proj = await rest(t, '/api/v1/projects', {'name': 'Home'});
      final id = await rest(t, '/api/v1/tasks', {
        'title': 'Plan trip', 'description': 'Book the train first', 'project_id': proj, 'labels': ['travel'], //
        'due_date': '2026-10-22', 'due_time': '09:00', 'recurrence': 'every thursday', 'priority': 2,
      });
      final a = await rest(t, '/api/v1/tasks', {'title': 'Book train', 'parent_id': id});
      await rest(t, '/api/v1/tasks', {'title': 'Pack bags', 'parent_id': id});
      await rest(t, '/api/v1/comments', {'task_id': id, 'content': 'Ask Sam about dates'});
      await run(t, 'complete_task', {'task_id': a});

      final task = (await run(t, 'get_task', {'task_id': id}))['task'] as Map;
      expect(task['title'], 'Plan trip');
      expect(task['description'], 'Book the train first');
      expect(task['project_name'], 'Home');
      expect(task['labels'], ['travel']);
      expect(task['priority'], 2);
      expect(task['due'], {'date': '2026-10-22', 'time': '09:00', 'recurrence': 'every thursday'});
      expect(task['is_completed'], false);
      expect(task['created_at'], isNotEmpty);
      final subs = {for (final s in task['subtasks'] as List) (s as Map)['title']: s['is_completed']};
      expect(subs, {'Book train': true, 'Pack bags': false});
      expect(((task['comments'] as List).single as Map)['content'], 'Ask Sam about dates');
    });

    test('get_task on an unknown task, or on someone else\'s, says there is no such task', () async {
      final mine = (await addTask(t, 'Private'))['id'];
      expect(await refused(t, 'get_task', {'task_id': 'nope'}), contains('No such task'));
      expect(await refused(tokenFor(bob), 'get_task', {'task_id': mine}), contains('No such task'));
      expect(await refused(t, 'get_task', {}), contains('task_id is required'));
    });
  });

  group('finding tasks', () {
    late String t;
    setUp(() async {
      t = tokenFor(alice);
      await addTask(t, 'Old report 2026-10-10 p1');
      await addTask(t, 'Pay rent 2026-10-19 %money');
      await addTask(t, 'Dentist 2026-10-21 p2');
      await addTask(t, 'Taxes 2026-10-30');
      await addTask(t, 'Someday read');
      await rest(t, '/api/v1/tasks', {'title': 'Water plants', 'due_date': '2026-10-22', 'recurrence': 'every thursday'});
      await rest(t, '/api/v1/tasks', {'title': 'Call bank', 'description': 'ask about the mortgage'});
      final done = await addTask(t, 'Finished thing 2026-10-18');
      await run(t, 'complete_task', {'task_id': done['id']});
    });

    test('open tasks by default, soonest first with undated ones last', () async {
      final all = await titles(t);
      expect(all.take(5), ['Old report', 'Pay rent', 'Dentist', 'Water plants', 'Taxes']);
      expect(all.skip(5), unorderedEquals(['Someday read', 'Call bank']));
      expect(all, isNot(contains('Finished thing')));
    });

    test('status picks open, completed or all, so the assistant can check what is already done', () async {
      expect(await titles(t, {'status': 'completed'}), ['Finished thing']);
      expect(await titles(t, {'status': 'all'}), contains('Finished thing'));
      expect((await titles(t, {'status': 'all'})).length, 8);
      expect(await titles(t, {'status': 'open'}), isNot(contains('Finished thing')));
      expect(await refused(t, 'list_tasks', {'status': 'finished'}), contains('status'));
    });

    test('text search looks in titles and notes, any capitals, every word must be there', () async {
      expect(await titles(t, {'query': 'REPORT'}), ['Old report']);
      expect(await titles(t, {'query': 'mortgage'}), ['Call bank']);
      expect(await titles(t, {'query': 'Bank MORTGAGE'}), ['Call bank']);
      expect(await titles(t, {'query': 'bank report'}), isEmpty);
    });

    test('date presets use the owner\'s today', () async {
      expect(await titles(t, {'when': 'overdue'}), ['Old report']);
      expect(await titles(t, {'when': 'today'}), ['Pay rent']);
      expect(await titles(t, {'when': 'next_7_days'}), ['Pay rent', 'Dentist', 'Water plants']);
      expect(await titles(t, {'when': 'tomorrow', 'local_now': '2026-10-20T08:00'}), ['Dentist']);
      expect(await titles(t, {'when': 'overdue', 'local_now': '2026-10-30T08:00'}), ['Old report', 'Pay rent', 'Dentist', 'Water plants']);
      expect(await titles(t, {'when': 'no_due_date'}), unorderedEquals(['Someday read', 'Call bank']));
      expect(await refused(t, 'list_tasks', {'when': 'soonish'}), contains('when'));
    });

    test('date ranges include both ends and leave out tasks without a date', () async {
      expect(await titles(t, {'due_after': '2026-10-21', 'due_before': '2026-10-30'}), ['Dentist', 'Water plants', 'Taxes']);
      expect(await titles(t, {'due_before': '2026-10-10'}), ['Old report']);
      expect(await titles(t, {'due_after': '2026-10-30'}), ['Taxes']);
      expect(await titles(t, {'due_date': '2026-10-21'}), ['Dentist']);
      expect(await refused(t, 'list_tasks', {'due_after': 'next week'}), contains('due_after'));
    });

    test('priority and repeat filters', () async {
      expect(await titles(t, {'priority': 1}), ['Old report']);
      expect(await titles(t, {'priority': 2}), ['Dentist']);
      expect(await titles(t, {'has_recurrence': true}), ['Water plants']);
      expect(await titles(t, {'has_recurrence': false}), isNot(contains('Water plants')));
      expect(await refused(t, 'list_tasks', {'priority': 7}), contains('priority'));
    });

    test('a section by name (inside its project) and the subtasks of a task', () async {
      final proj = await rest(t, '/api/v1/projects', {'name': 'Research'});
      final sec = await rest(t, '/api/v1/sections', {'project_id': proj, 'name': 'Reading'});
      final parent = await rest(t, '/api/v1/tasks', {'title': 'Survey', 'project_id': proj, 'section_id': sec});
      await rest(t, '/api/v1/tasks', {'title': 'Skim abstracts', 'parent_id': parent});
      expect(await titles(t, {'project_id': 'Research', 'section_id': 'Reading'}), unorderedEquals(['Survey', 'Skim abstracts']));
      expect(await titles(t, {'section_id': sec}), unorderedEquals(['Survey', 'Skim abstracts']));
      expect(await titles(t, {'parent_id': parent}), ['Skim abstracts']);
      expect(await refused(t, 'list_tasks', {'section_id': 'Nowhere'}), contains('No section called "Nowhere"'));
    });

    test('long answers come in pages and say how to get the next one', () async {
      final first = await run(t, 'list_tasks', {'limit': 3});
      expect(first['count'], 7);
      expect((first['tasks'] as List).length, 3);
      expect(first['note'], contains('offset'));
      final second = await run(t, 'list_tasks', {'limit': 3, 'offset': 3});
      final last = await run(t, 'list_tasks', {'limit': 3, 'offset': 6});
      final ids = {for (final x in [...first['tasks'] as List, ...second['tasks'] as List, ...last['tasks'] as List]) (x as Map)['id']};
      expect(ids.length, 7);
      expect(last.containsKey('note'), false);
      expect(await refused(t, 'list_tasks', {'limit': 0}), contains('limit'));
    });
  });

  group('changing tasks', () {
    late String t;
    setUp(() => t = tokenFor(alice));

    test('update_task changes any field, taking projects, sections and labels by name', () async {
      final proj = await rest(t, '/api/v1/projects', {'name': 'Research'});
      await rest(t, '/api/v1/sections', {'project_id': proj, 'name': 'Reading'});
      final id = (await addTask(t, 'Draft intro'))['id'];
      final u = (await run(t, 'update_task', {
        'task_id': id, 'title': 'Draft the intro', 'description': 'two pages', 'due_date': '2026-10-22', 'due_time': '15:30', //
        'recurrence': 'every thursday', 'priority': 2, 'project_id': 'research', 'section_id': 'reading', 'labels': ['writing', 'uni'],
      }))['updated'] as Map;
      expect(u['title'], 'Draft the intro');
      expect(u['description'], 'two pages');
      expect(u['due'], {'date': '2026-10-22', 'time': '15:30', 'recurrence': 'every thursday'});
      expect(u['priority'], 2);
      expect(u['project_name'], 'Research');
      expect(u['section_name'], 'Reading');
      expect(u['labels'], ['uni', 'writing']);
      expect(u['updated_at'], isNotEmpty);
    });

    test('null clears: no date also drops the time and repeat, no section', () async {
      final proj = await rest(t, '/api/v1/projects', {'name': 'Research'});
      final sec = await rest(t, '/api/v1/sections', {'project_id': proj, 'name': 'Reading'});
      final id = await rest(t, '/api/v1/tasks', {'title': 'X', 'project_id': proj, 'section_id': sec, 'due_date': '2026-10-22', 'due_time': '09:00', 'recurrence': 'every thursday'});
      final cleared = (await run(t, 'update_task', {'task_id': id, 'due_date': null, 'section_id': null}))['updated'] as Map;
      expect(cleared['due'], isNull);
      expect(cleared['section_id'], isNull);
      expect(cleared['project_name'], 'Research');
    });

    test('a task becomes a subtask and goes back to the top, and takes its parent\'s project along', () async {
      final proj = await rest(t, '/api/v1/projects', {'name': 'Home'});
      final parent = await rest(t, '/api/v1/tasks', {'title': 'Garden', 'project_id': proj});
      final child = (await addTask(t, 'Mow lawn'))['id'];
      final inside = (await run(t, 'update_task', {'task_id': child, 'parent_id': parent}))['updated'] as Map;
      expect(inside['parent_id'], parent);
      expect(inside['project_name'], 'Home');
      final top = (await run(t, 'update_task', {'task_id': child, 'parent_id': null}))['updated'] as Map;
      expect(top['parent_id'], isNull);
      expect(await refused(t, 'update_task', {'task_id': parent, 'parent_id': parent}), contains('inside itself'));
    });

    test('labels can be replaced, or added to and removed from without touching the rest', () async {
      final id = (await addTask(t, 'Tag me %a %b'))['id'];
      Future<List> labelsAfter(Map<String, Object?> change) async => ((await run(t, 'update_task', {'task_id': id, ...change}))['updated'] as Map)['labels'] as List;
      expect(await labelsAfter({'add_labels': ['c']}), ['a', 'b', 'c']);
      expect(await labelsAfter({'remove_labels': ['a']}), ['b', 'c']);
      expect(await labelsAfter({'add_labels': ['%d'], 'remove_labels': ['b']}), ['c', 'd']);
      expect(await labelsAfter({'labels': ['x']}), ['x']);
    });

    test('mistakes come back as plain messages and change nothing', () async {
      final id = (await addTask(t, 'Stay as I am'))['id'];
      expect(await refused(t, 'update_task', {'task_id': 'nope', 'priority': 1}), contains('No such task'));
      expect(await refused(t, 'update_task', {'task_id': id}), contains('Nothing to change'));
      expect(await refused(t, 'update_task', {'task_id': id, 'priority': 9}), contains('priority'));
      expect(await refused(t, 'update_task', {'task_id': id, 'due_date': '10/22'}), contains('due_date'));
      expect(await refused(t, 'update_task', {'task_id': id, 'title': '  '}), contains('title'));
      expect(await refused(t, 'update_task', {'task_id': id, 'project_id': 'Nowhere'}), contains('No project called "Nowhere"'));
      expect(await refused(t, 'update_task', {'task_id': id, 'section_id': 'Nope'}), contains('No section called "Nope"'));
      expect(await refused(tokenFor(bob), 'update_task', {'task_id': id, 'priority': 1}), contains('No such task'));
      final still = (await run(t, 'get_task', {'task_id': id}))['task'] as Map;
      expect(still['title'], 'Stay as I am');
      expect(still['priority'], 4);
    });

    test('reopen_task puts a finished task back among the open ones', () async {
      final id = (await addTask(t, 'Back again'))['id'];
      await run(t, 'complete_task', {'task_id': id});
      expect(await titles(t), isEmpty);
      final reopened = (await run(t, 'reopen_task', {'task_id': id}))['reopened'] as Map;
      expect(reopened['is_completed'], false);
      expect(reopened['completed_at'], isNull);
      expect(await titles(t), ['Back again']);
      expect(((await run(t, 'reopen_task', {'task_id': id}))['reopened'] as Map)['is_completed'], false, reason: 'already open is fine');
      expect(await refused(t, 'reopen_task', {'task_id': 'nope'}), contains('No such task'));
    });

    test('delete_task moves a task to the trash with its subtasks, or lifts the subtasks up', () async {
      final parent = await rest(t, '/api/v1/tasks', {'title': 'Parent'});
      await rest(t, '/api/v1/tasks', {'title': 'Child', 'parent_id': parent});
      final gone = await run(t, 'delete_task', {'task_id': parent});
      expect((gone['deleted'] as Map)['title'], 'Parent');
      expect(gone['subtasks_deleted'], 1);
      expect(await titles(t, {'status': 'all'}), isEmpty);

      final p2 = await rest(t, '/api/v1/tasks', {'title': 'Parent 2'});
      final c2 = await rest(t, '/api/v1/tasks', {'title': 'Child 2', 'parent_id': p2});
      final lifted = await run(t, 'delete_task', {'task_id': p2, 'with_subtasks': false});
      expect(lifted['subtasks_deleted'], 0);
      expect(await titles(t), ['Child 2']);
      expect(((await run(t, 'get_task', {'task_id': c2}))['task'] as Map)['parent_id'], isNull);
      expect(await refused(t, 'delete_task', {'task_id': p2}), contains('No such task'));
    });

    test('bulk_update_tasks changes several at once, all by the same change', () async {
      final ids = [for (final n in ['One', 'Two', 'Three']) (await addTask(t, n))['id'] as String];
      final r = await run(t, 'bulk_update_tasks', {'task_ids': ids, 'changes': {'priority': 1, 'add_labels': ['urgent'], 'due_date': '2026-10-21'}});
      expect((r['updated'] as List).length, 3);
      expect(r['failed'], isEmpty);
      for (final x in await listed(t)) {
        expect(x['priority'], 1);
        expect(x['labels'], ['urgent']);
        expect((x['due'] as Map)['date'], '2026-10-21');
      }
    });

    test('bulk_update_tasks changes nothing when one id is unknown, and reports a task that cannot take the change', () async {
      final ids = [for (final n in ['One', 'Two', 'Three']) (await addTask(t, n))['id'] as String];
      final msg = await refused(t, 'bulk_update_tasks', {'task_ids': [ids.first, 'ghost'], 'changes': {'priority': 1}});
      expect(msg, contains('ghost'));
      expect((await listed(t)).every((x) => x['priority'] == 4), isTrue);

      final r = await run(t, 'bulk_update_tasks', {'task_ids': ids, 'changes': {'parent_id': ids.first}});
      expect(((r['failed'] as List).single as Map)['task_id'], ids.first);
      expect(((r['failed'] as List).single as Map)['error'], contains('inside itself'));
      expect((r['updated'] as List).length, 2);
    });

    test('bulk calls need ids and a change, and take at most 50 tasks', () async {
      expect(await refused(t, 'bulk_update_tasks', {'task_ids': <String>[], 'changes': {'priority': 1}}), contains('task_ids'));
      expect(await refused(t, 'bulk_update_tasks', {'task_ids': ['a'], 'changes': <String, Object?>{}}), contains('changes'));
      expect(await refused(t, 'bulk_update_tasks', {'task_ids': [for (var i = 0; i < 51; i++) 'id$i'], 'changes': {'priority': 1}}), contains('at most 50'));
      expect(await refused(t, 'bulk_delete_tasks', {'task_ids': [for (var i = 0; i < 51; i++) 'id$i']}), contains('at most 50'));
    });

    test('bulk_delete_tasks trashes several, or none if one id is unknown', () async {
      final ids = [for (final n in ['One', 'Two', 'Three']) (await addTask(t, n))['id'] as String];
      expect(await refused(t, 'bulk_delete_tasks', {'task_ids': [ids[0], 'ghost']}), contains('ghost'));
      expect((await titles(t)).length, 3);
      final r = await run(t, 'bulk_delete_tasks', {'task_ids': [ids[0], ids[1]]});
      expect((r['deleted'] as List).length, 2);
      expect(await titles(t), ['Three']);
    });
  });

  group('projects, sections and labels', () {
    late String t;
    setUp(() => t = tokenFor(alice));

    test('create_project takes a hex colour and a parent by name; update_project renames, favourites and archives', () async {
      final garden = (await run(t, 'create_project', {'name': 'Garden', 'color': '#336699', 'is_favorite': true}))['created'] as Map;
      expect(garden['name'], 'Garden');
      expect(garden['color'], 0xFF336699);
      expect(garden['is_favorite'], true);
      final sub = (await run(t, 'create_project', {'name': 'Veg patch', 'parent_id': 'garden'}))['created'] as Map;
      expect(sub['parent_id'], garden['id']);
      final renamed = (await run(t, 'update_project', {'project_id': 'Garden', 'name': 'Yard', 'color': 255}))['updated'] as Map;
      expect(renamed['name'], 'Yard');
      expect(renamed['color'], 255);
      await run(t, 'update_project', {'project_id': sub['id'], 'is_archived': true});
      final names = ((await run(t, 'list_projects'))['projects'] as List).map((e) => (e as Map)['name']);
      expect(names, containsAll(['Inbox', 'Yard']));
      expect(names, isNot(contains('Veg patch')));
      final withArchived = ((await run(t, 'list_projects', {'include_archived': true}))['projects'] as List).map((e) => (e as Map)['name']);
      expect(withArchived, contains('Veg patch'));
      expect(await refused(t, 'create_project', {'name': 'Bad', 'color': 'blue'}), contains('color'));
      expect(await refused(t, 'create_project', {'name': ' '}), contains('name'));
    });

    test('delete_project sends its tasks to the Inbox, or deletes them when asked; the Inbox stays', () async {
      final keep = await rest(t, '/api/v1/projects', {'name': 'Keep tasks'});
      final drop = await rest(t, '/api/v1/projects', {'name': 'Drop tasks'});
      await rest(t, '/api/v1/tasks', {'title': 'Survivor', 'project_id': keep});
      await rest(t, '/api/v1/tasks', {'title': 'Doomed', 'project_id': drop});
      final a = await run(t, 'delete_project', {'project_id': 'Keep tasks'});
      expect(a['tasks_affected'], 1);
      expect(a['tasks'], contains('Inbox'));
      final b = await run(t, 'delete_project', {'project_id': drop, 'delete_tasks': true});
      expect(b['tasks'], contains('deleted'));
      final left = {for (final x in await listed(t, {'status': 'all'})) x['title']: x['project_name']};
      expect(left, {'Survivor': 'Inbox'});
      expect(await refused(t, 'delete_project', {'project_id': 'Inbox'}), contains('Inbox'));
      expect(await refused(t, 'delete_project', {'project_id': 'Gone'}), contains('No project called'));
    });

    test('sections: create in a project by name, list one project or all, rename, delete', () async {
      final research = await rest(t, '/api/v1/projects', {'name': 'Research'});
      await rest(t, '/api/v1/projects', {'name': 'Home'});
      final reading = (await run(t, 'create_section', {'project_id': 'research', 'name': 'Reading'}))['created'] as Map;
      expect(reading['project_id'], research);
      await run(t, 'create_section', {'project_id': 'Home', 'name': 'Chores'});
      List names(Map r) => [for (final s in r['sections'] as List) (s as Map)['name']];
      expect(names(await run(t, 'list_sections', {'project_id': 'Research'})), ['Reading']);
      final all = await run(t, 'list_sections');
      expect(names(all), unorderedEquals(['Reading', 'Chores']));
      expect(((all['sections'] as List).first as Map)['project_name'], isNotEmpty);
      final renamed = (await run(t, 'update_section', {'section_id': reading['id'], 'name': 'Papers'}))['updated'] as Map;
      expect(renamed['name'], 'Papers');
      final task = await rest(t, '/api/v1/tasks', {'title': 'In a section', 'project_id': research, 'section_id': reading['id']});
      await run(t, 'delete_section', {'section_id': 'Papers', 'project_id': 'Research'});
      final after = (await run(t, 'get_task', {'task_id': task}))['task'] as Map;
      expect(after['section_id'], isNull);
      expect(after['section_name'], isNull);
      expect(names(await run(t, 'list_sections', {'project_id': 'Research'})), isEmpty);
      expect(await refused(t, 'create_section', {'project_id': 'Nowhere', 'name': 'X'}), contains('No project called'));
      expect(await refused(t, 'update_section', {'section_id': 'nope', 'name': 'X'}), contains('No section called'));
    });

    test('labels: create once, rename and recolour (tasks show the new name), delete (comes off tasks)', () async {
      final home = (await run(t, 'create_label', {'name': '%Home'}))['created'] as Map;
      expect(home['name'], 'Home');
      expect(((await run(t, 'create_label', {'name': 'home'}))['created'] as Map)['id'], home['id'], reason: 'no duplicate');
      await run(t, 'create_label', {'name': 'Work'});
      final listedLabels = ((await run(t, 'list_labels'))['labels'] as List).map((e) => (e as Map)['name']);
      expect(listedLabels, unorderedEquals(['Home', 'Work']));
      await addTask(t, 'Vacuum %Home');
      final renamed = (await run(t, 'update_label', {'label_id': 'home', 'name': 'House', 'color': '#FF0000'}))['updated'] as Map;
      expect(renamed['name'], 'House');
      expect(renamed['color'], 0xFFFF0000);
      expect((await listed(t)).single['labels'], ['House']);
      expect(await refused(t, 'update_label', {'label_id': 'House', 'name': 'work'}), contains('already'));
      await run(t, 'delete_label', {'label_id': 'House'});
      expect((await listed(t)).single['labels'], isEmpty);
      expect(((await run(t, 'list_labels'))['labels'] as List).map((e) => (e as Map)['name']), ['Work']);
      expect(await refused(t, 'delete_label', {'label_id': 'House'}), contains('No label called'));
    });
  });

  group('looking across several things, and bulk writes', () {
    late String t;
    setUp(() => t = tokenFor(alice));

    test('get_workspace_overview gives projects with counts, sections, labels and the counts of what needs attention', () async {
      final home = await rest(t, '/api/v1/projects', {'name': 'Home'});
      await run(t, 'create_section', {'project_id': home, 'name': 'Kitchen'});
      await run(t, 'create_label', {'name': 'errands'});
      await addTask(t, 'Old thing 2026-10-10');
      await addTask(t, 'Pay rent 2026-10-19 #Home');
      await addTask(t, 'Someday');
      final done = await addTask(t, 'Done already');
      await run(t, 'complete_task', {'task_id': done['id']});

      final o = await run(t, 'get_workspace_overview', {'local_now': '2026-10-19T09:00'});
      expect(o['today'], '2026-10-19');
      expect(o['counts'], {'open': 3, 'overdue': 1, 'today': 1, 'inbox': 2});
      final byName = <Object?, Map>{for (final p in o['projects'] as List) (p as Map)['name']: p};
      expect(byName['Inbox']!['open_tasks'], 2);
      expect(byName['Home']!['open_tasks'], 1);
      expect(((o['sections'] as List).single as Map)['project_name'], 'Home');
      expect(((o['labels'] as List).single as Map)['name'], 'errands');
      expect(o.containsKey('tasks'), isFalse);

      final withTasks = await run(t, 'get_workspace_overview', {'local_now': '2026-10-19T09:00', 'include_tasks': ['overdue', 'today']});
      final lists = withTasks['tasks'] as Map;
      expect([for (final x in lists['overdue'] as List) (x as Map)['title']], ['Old thing']);
      expect([for (final x in lists['today'] as List) (x as Map)['title']], ['Pay rent']);
      expect(lists.containsKey('inbox'), isFalse);
      expect(await refused(t, 'get_workspace_overview', {'include_tasks': ['everything']}), contains('include_tasks'));
    });

    test('list_tasks takes lists of task ids, projects and labels, and says which ids are missing', () async {
      final home = await rest(t, '/api/v1/projects', {'name': 'Home'});
      final work = await rest(t, '/api/v1/projects', {'name': 'Work'});
      final a = await addTask(t, 'A #Home %x %y');
      final b = await addTask(t, 'B #Work %x');
      await addTask(t, 'C %y');
      final done = await addTask(t, 'D #Home');
      await run(t, 'complete_task', {'task_id': done['id']});

      expect(await titles(t, {'project_ids': [home, 'Work']}), unorderedEquals(['A', 'B']));
      expect(await titles(t, {'labels': ['x', '%y']}), unorderedEquals(['A', 'B', 'C']));
      expect(await titles(t, {'labels': ['x', 'y'], 'match_all': true}), ['A']);
      expect(await titles(t, {'project_id': 'Home', 'label': 'x'}), ['A']);
      expect(await titles(t, {'project_ids': [work], 'labels': ['y']}), isEmpty);

      final r = await run(t, 'list_tasks', {'task_ids': [a['id'], b['id'], done['id'], 'ghost']});
      expect([for (final x in r['tasks'] as List) (x as Map)['title']], unorderedEquals(['A', 'B', 'D']));
      expect(r['missing'], ['ghost']);
      expect(await refused(t, 'list_tasks', {'task_ids': 'A'}), contains('task_ids'));
      expect(await refused(t, 'list_tasks', {'project_ids': ['Nowhere']}), contains('No project called'));
    });

    test('bulk_create_tasks adds several: Quick Add lines, extra fields, a default project, and reports the ones that fail', () async {
      await rest(t, '/api/v1/projects', {'name': 'Home'});
      final r = await run(t, 'bulk_create_tasks', {
        'local_now': '2026-10-19T09:00',
        'project': 'Home',
        'tasks': [
          'Buy milk tomorrow 5pm p2',
          {'text': 'Fix tap', 'description': 'ask Sam', 'labels': ['urgent'], 'priority': 1},
          {'text': 'Plan trip', 'project': 'Inbox'},
          {'text': 'Broken', 'project': 'Nowhere'},
        ],
      });
      final created = r['created'] as List;
      expect(created.length, 3);
      expect(created[0]['project_name'], 'Home');
      expect(created[0]['priority'], 2);
      expect(created[0]['due'], containsPair('date', '2026-10-20'));
      expect(created[1]['description'], 'ask Sam');
      expect(created[1]['labels'], ['urgent']);
      expect(created[1]['priority'], 1);
      expect(created[2]['project_name'], 'Inbox');
      final failed = r['failed'] as List;
      expect(failed.single['item'], 4);
      expect(failed.single['error'], contains('No project called "Nowhere"'));
      expect((await titles(t)).length, 3);
    });

    test('a task whose extra fields are wrong is not left half-made', () async {
      final r = await run(t, 'bulk_create_tasks', {'tasks': ['Fine', {'text': 'Bad date', 'due_date': '10/22'}]});
      expect((r['created'] as List).length, 1);
      expect(((r['failed'] as List).single as Map)['error'], contains('due_date'));
      expect(await titles(t), ['Fine']);
    });

    test('atomic: one bad item and nothing is saved, not even the ones before it', () async {
      final msg = await refused(t, 'bulk_create_tasks', {'atomic': true, 'tasks': ['First', 'Second', {'text': 'Third', 'project': 'Nowhere'}]});
      expect(msg, contains('Nothing was saved'));
      expect(msg, contains('Nowhere'));
      expect(await titles(t), isEmpty);
      final ok = await run(t, 'bulk_create_tasks', {'atomic': true, 'tasks': ['First', 'Second']});
      expect((ok['created'] as List).length, 2);
    });

    test('atomic updates roll back every change, and the model sees the old values afterwards', () async {
      final ids = [for (final n in ['One', 'Two']) (await addTask(t, n))['id'] as String];
      final msg = await refused(t, 'bulk_update_tasks', {
        'atomic': true,
        'items': [
          {'task_id': ids[0], 'changes': {'priority': 1}},
          {'task_id': ids[1], 'changes': {'priority': 9}},
        ],
      });
      expect(msg, contains('Nothing was saved'));
      expect((await listed(t)).every((x) => x['priority'] == 4), isTrue);
    });

    test('a rolled-back change tells no webhook or calendar, a kept one does', () async {
      final told = <int>[];
      store.onApplied = (user, applied) => told.add(applied.length);
      await refused(t, 'bulk_create_tasks', {'atomic': true, 'tasks': ['First', {'text': 'Bad', 'project': 'Nowhere'}]});
      expect(told, isEmpty);
      await run(t, 'bulk_create_tasks', {'atomic': true, 'tasks': ['First', 'Second']});
      expect(told, isNotEmpty);
    });

    test('bulk_update_tasks can give each task its own change, and project_id null means the Inbox', () async {
      await rest(t, '/api/v1/projects', {'name': 'Home'});
      final one = await addTask(t, 'One #Home');
      final two = await addTask(t, 'Two');
      final r = await run(t, 'bulk_update_tasks', {
        'items': [
          {'task_id': one['id'], 'changes': {'project_id': null, 'add_labels': ['moved']}},
          {'task_id': two['id'], 'changes': {'project_id': 'Home', 'priority': 1}},
        ],
      });
      expect((r['updated'] as List).length, 2);
      final byTitle = {for (final x in await listed(t)) x['title']: x};
      expect(byTitle['One']!['project_name'], 'Inbox');
      expect(byTitle['One']!['labels'], ['moved']);
      expect(byTitle['Two']!['project_name'], 'Home');
      expect(byTitle['Two']!['priority'], 1);
      expect(byTitle['Two']!['labels'], isEmpty);

      final single = await run(t, 'update_task', {'task_id': two['id'], 'project_id': null});
      expect((single['updated'] as Map)['project_name'], 'Inbox');
    });

    test('bulk_update_tasks sets, adds and removes labels on all of them at once', () async {
      final ids = [for (final n in ['One %a', 'Two %b']) (await addTask(t, n))['id'] as String];
      await run(t, 'bulk_update_tasks', {'task_ids': ids, 'changes': {'add_labels': ['c']}});
      expect({for (final x in await listed(t)) x['title']: x['labels']}, {'One': ['a', 'c'], 'Two': ['b', 'c']});
      await run(t, 'bulk_update_tasks', {'task_ids': ids, 'changes': {'remove_labels': ['c', 'a']}});
      expect({for (final x in await listed(t)) x['title']: x['labels']}, {'One': <String>[], 'Two': ['b']});
      await run(t, 'bulk_update_tasks', {'task_ids': ids, 'changes': {'labels': ['z']}});
      expect((await listed(t)).every((x) => (x['labels'] as List).single == 'z'), isTrue);
    });

    test('bulk_update_tasks wants task_ids with changes, or items, not both, and every id must exist', () async {
      final id = (await addTask(t, 'One'))['id'];
      expect(await refused(t, 'bulk_update_tasks', {'items': [{'task_id': id, 'changes': {'priority': 1}}], 'task_ids': [id]}), contains('not both'));
      expect(await refused(t, 'bulk_update_tasks', {'items': [{'task_id': id}]}), contains('changes'));
      expect(await refused(t, 'bulk_update_tasks', {'items': <Object>[]}), contains('items'));
      expect(await refused(t, 'bulk_update_tasks', {'items': [{'task_id': 'ghost', 'changes': {'priority': 1}}]}), contains('ghost'));
      expect(await refused(t, 'bulk_update_tasks', {}), contains('task_ids'));
    });

    test('bulk_complete_tasks completes several, repeating ones move on, and completed: false reopens', () async {
      final a = await addTask(t, 'A');
      final b = await addTask(t, 'B');
      final weekly = await addTask(t, 'Weekly 2026-10-19 every monday');
      final r = await run(t, 'bulk_complete_tasks', {'task_ids': [a['id'], b['id'], weekly['id']]});
      expect((r['completed'] as List).length, 3);
      expect(r['failed'], isEmpty);
      expect(await titles(t), ['Weekly']);
      expect((await listed(t)).single['due'], containsPair('date', '2026-10-26'));
      final back = await run(t, 'bulk_complete_tasks', {'task_ids': [a['id'], b['id']], 'completed': false});
      expect((back['reopened'] as List).length, 2);
      expect(await titles(t), unorderedEquals(['A', 'B', 'Weekly']));
      expect(await refused(t, 'bulk_complete_tasks', {'task_ids': [a['id'], 'ghost']}), contains('ghost'));
      expect(await refused(t, 'bulk_complete_tasks', {'task_ids': [for (var i = 0; i < 51; i++) 'id$i']}), contains('at most 50'));
    });

    test('bulk_create_projects makes several, a later one inside an earlier one; bulk_create_labels does not duplicate', () async {
      final r = await run(t, 'bulk_create_projects', {
        'projects': [
          'Home',
          {'name': 'Garden', 'parent_id': 'Home', 'color': '#112233', 'is_favorite': true},
          {'name': ''},
        ],
      });
      final created = r['created'] as List;
      expect(created.map((e) => (e as Map)['name']), ['Home', 'Garden']);
      expect(created[1]['parent_id'], created[0]['id']);
      expect(created[1]['is_favorite'], true);
      expect(((r['failed'] as List).single as Map)['item'], 3);

      final l = await run(t, 'bulk_create_labels', {'labels': ['a', {'name': 'b', 'color': '#8D75B4'}, 'A']});
      final labels = l['created'] as List;
      expect(labels.length, 3);
      expect(labels[2]['id'], labels[0]['id']);
      expect(((await run(t, 'list_labels'))['labels'] as List).length, 2);
      expect(await refused(t, 'bulk_create_labels', {'labels': <String>[]}), contains('labels'));
      expect(await refused(t, 'bulk_create_projects', {'projects': 'Home'}), contains('projects'));
    });

    test('every bulk tool says in its description when to use it, and the instructions point at them', () async {
      final all = (await post('/mcp', rpc('tools/list'), token: t)).json['result']['tools'] as List;
      for (final tool in all.where((e) => (e['name'] as String).startsWith('bulk_') && !(e['name'] as String).startsWith('bulk_delete'))) {
        expect(tool['description'], anyOf(contains('prefer this'), contains('Prefer this')), reason: tool['name'] as String);
      }
      final r = await post('/mcp', rpc('initialize', {'protocolVersion': '2025-06-18'}), token: t);
      final text = r.json['result']['instructions'] as String;
      expect(text, contains('get_workspace_overview'));
      expect(text, contains('bulk_create_tasks'));
    });
  });

  group('permissions and guidance for the new tools', () {
    test('a read-only token is refused by every tool that changes anything, with what to do about it', () async {
      final ro = tokenFor(alice, readOnly: true);
      for (final tool in writeTools) {
        expect(await refused(ro, tool, {}), contains('read-only'), reason: tool);
      }
      for (final tool in ['list_sections', 'list_labels']) {
        expect(await run(ro, tool), isNotEmpty, reason: tool);
      }
    });

    test('one person\'s tasks, projects, sections and labels are never reachable by another\'s token', () async {
      final t = tokenFor(alice);
      final b = tokenFor(bob);
      final proj = await rest(t, '/api/v1/projects', {'name': 'Secret'});
      await run(t, 'create_label', {'name': 'hidden'});
      final sec = (await run(t, 'create_section', {'project_id': proj, 'name': 'Inner'}))['created'] as Map;
      expect(await refused(b, 'update_project', {'project_id': proj, 'name': 'Mine now'}), contains('No project called'));
      expect(await refused(b, 'delete_section', {'section_id': sec['id']}), contains('No section called'));
      expect(await refused(b, 'delete_label', {'label_id': 'hidden'}), contains('No label called'));
      expect(((await run(b, 'list_projects'))['projects'] as List).map((e) => (e as Map)['name']), ['Inbox']);
      expect((await run(b, 'list_labels'))['labels'], isEmpty);
    });

    test('the instructions tell an assistant that delete means the trash and to ask first', () async {
      final r = await post('/mcp', rpc('initialize', {'protocolVersion': '2025-06-18'}), token: tokenFor(alice));
      final text = r.json['result']['instructions'] as String;
      expect(text, contains('trash'));
      expect(text, contains('ask'));
    });
  });

  group('reminding at a place, and alarms', () {
    late String t;
    setUp(() => t = tokenFor(alice));

    const ramada = {'name': 'Ramada Hotel & Suites by Wyndham Erbil 32 Park', 'lat': 36.1918633, 'lng': 43.9553303, 'radius_m': 250, 'trigger': 'enter'};

    /// What the phone gets of [table] at its next sync, as row -> column -> value (deleted rows left out).
    Map<String, Map<String, Object?>> onPhone(String table) => store.snapshot(alice.id)[table] ?? {};

    test('a GPS task with an alarm is made, returned everywhere, and stored the way the phone reads it', () async {
      final made = await addTask(t, 'Buy medicine for Sanat p1', {'location': ramada, 'alert_mode': 'alarm', 'speak_title': true});
      expect(made['title'], 'Buy medicine for Sanat');
      for (final view in [made, (await run(t, 'get_task', {'task_id': made['id']}))['task'] as Map, (await listed(t)).single]) {
        expect(view['location'], ramada);
        expect((view['alert_mode'], view['speak_title']), ('alarm', true));
      }
      final place = onPhone('places').entries.single;
      expect(place.value, containsPair('latitude', 36.1918633));
      expect(place.value, containsPair('longitude', 43.9553303));
      expect(place.value, containsPair('radius_meters', 250));
      final reminder = onPhone('location_reminders').values.single;
      expect((reminder['task_id'], reminder['place_id'], reminder['kind']), (made['id'], place.key, 'arrive'));
      final task = onPhone('tasks')[made['id']]!;
      expect((task['alert_mode'], task['speak_title']), ('alarm', 1));
    });

    test('a plain task has an ordinary notification and no location', () async {
      final made = await addTask(t, 'Plain');
      expect((made['alert_mode'], made.containsKey('location'), made.containsKey('speak_title')), ('notification', false, false));
      final got = (await run(t, 'get_task', {'task_id': made['id']}))['task'] as Map;
      expect(got.containsKey('location'), isTrue);
      expect(got['location'], isNull);
    });

    test('the defaults are entering, and 200 metres', () async {
      final made = await addTask(t, 'Pick up parcel', {'location': {'name': 'Post office', 'lat': 36, 'lng': 44}});
      expect(made['location'], {'name': 'Post office', 'lat': 36.0, 'lng': 44.0, 'radius_m': 200, 'trigger': 'enter'});
    });

    test('update_task sets, adjusts, replaces and clears it, and leaves it alone when it is not named', () async {
      final id = (await addTask(t, 'Talk to Sam'))['id'];
      Future<Object?> update(Map<String, Object?> change) async => ((await run(t, 'update_task', {'task_id': id, ...change}))['updated'] as Map)['location'];

      expect(await update({'location': ramada, 'alert_mode': 'alarm'}), ramada);
      expect(await update({'priority': 2}), ramada);
      expect(await update({'location': {'trigger': 'exit'}}), {...ramada, 'trigger': 'exit'});
      expect(await update({'location': {'radius_m': 400}}), {...ramada, 'trigger': 'exit', 'radius_m': 400});
      expect(onPhone('places'), hasLength(1), reason: 'the same place was adjusted');
      expect(await update({'location': {'name': 'Work', 'lat': 36.2, 'lng': 44.01}}), {'name': 'Work', 'lat': 36.2, 'lng': 44.01, 'radius_m': 200, 'trigger': 'enter'});
      expect(onPhone('location_reminders'), hasLength(1));
      expect(await update({'location': null}), isNull);
      expect(onPhone('location_reminders'), isEmpty);
      final after = (await run(t, 'update_task', {'task_id': id, 'alert_mode': 'notification'}))['updated'] as Map;
      expect(after['alert_mode'], 'notification');
    });

    test('a place is used again, by its name alone too, and other tasks keep their circle', () async {
      final first = (await addTask(t, 'One', {'location': ramada}))['id'];
      await addTask(t, 'Two', {'location': ramada});
      expect(onPhone('places'), hasLength(1));
      final byName = await addTask(t, 'Three', {'location': {'name': 'ramada hotel & suites by wyndham erbil 32 park', 'trigger': 'exit'}});
      expect(byName['location'], {...ramada, 'trigger': 'exit'});
      expect(onPhone('places'), hasLength(1));
      await run(t, 'update_task', {'task_id': byName['id'], 'location': {'radius_m': 500}});
      expect(((await run(t, 'get_task', {'task_id': byName['id']}))['task'] as Map)['location'], {...ramada, 'trigger': 'exit', 'radius_m': 500});
      expect(((await run(t, 'get_task', {'task_id': first}))['task'] as Map)['location'], ramada);
      expect(await refused(t, 'add_task', {'text': 'Four', 'location': {'name': 'Nowhere'}}), contains('No saved place'));
    });

    test('a Google Maps link works as url and inside a Quick Add line', () async {
      const link = 'https://www.google.com/maps/place/Ramada+Hotel/@36.19,43.95,17z/data=!3m1!4b1!4m6!3m5!1s0x0!8m2!3d36.1918633!4d43.9553303';
      const at = {'name': 'Ramada Hotel', 'lat': 36.1918633, 'lng': 43.9553303, 'radius_m': 200, 'trigger': 'enter'};
      expect((await addTask(t, 'A', {'location': {'url': link}}))['location'], at);
      final typed = await addTask(t, 'Collect badge $link p2');
      expect((typed['title'], typed['priority']), ('Collect badge', 2));
      expect(typed['location'], at);
      expect((await run(t, 'parse_preview', {'text': 'Collect badge $link'}))['location'], at);
      expect(await refused(t, 'add_task', {'text': 'B', 'location': {'url': 'https://maps.app.goo.gl/abc123'}}), contains('short Google Maps link'));
    });

    test('bulk_create_tasks and bulk_update_tasks take them too', () async {
      final r = await run(t, 'bulk_create_tasks', {
        'tasks': [
          {'text': 'With alarm', 'location': ramada, 'alert_mode': 'alarm'},
          'Plain',
          {'text': 'Broken', 'location': {'lat': 91, 'lng': 0}},
        ],
      });
      final created = (r['created'] as List).cast<Map>();
      expect([for (final c in created) [c['title'], c['alert_mode'], c['location']]], [['With alarm', 'alarm', ramada], ['Plain', 'notification', null]]);
      expect((r['failed'] as List).single['error'], contains('lat must be'));
      expect(await titles(t), isNot(contains('Broken')));
      final u = await run(t, 'bulk_update_tasks', {'task_ids': [for (final c in created) c['id']], 'changes': {'alert_mode': 'alarm', 'location': null}});
      expect([for (final c in (u['updated'] as List).cast<Map>()) (c['alert_mode'], c['location'])], [('alarm', null), ('alarm', null)]);
    });

    test('nonsense is refused with a reason, and nothing is left behind', () async {
      for (final (args, why) in <(Map<String, Object?>, String)>[
        ({'location': {'lat': 1}}, 'both lat and lng'),
        ({'location': {'lat': '36', 'lng': 44}}, 'must be a number'),
        ({'location': {'lat': 36, 'lng': 200}}, 'lng -180 to 180'),
        ({'location': {'lat': 36, 'lng': 44, 'radius_m': 5}}, 'radius_m'),
        ({'location': {'lat': 36, 'lng': 44, 'trigger': 'near'}}, 'trigger'),
        ({'location': {'lat': 36, 'lon': 44}}, 'no field "lon"'),
        ({'location': {}}, 'location needs'),
        ({'location': 'home'}, 'must be an object'),
        ({'alert_mode': 'siren'}, 'alert_mode must be "notification" or "alarm"'),
        ({'speak_title': 'yes'}, 'speak_title'),
      ]) {
        expect(await refused(t, 'add_task', {'text': 'x', ...args}), contains(why), reason: '$args');
      }
      expect(await titles(t), isEmpty);
      expect(onPhone('places'), isEmpty);
    });

    test('the schemas of all tools that make or change a task describe the fields', () async {
      final tools = {for (final x in (await post('/mcp', rpc('tools/list'), token: t)).json['result']['tools'] as List) x['name']: x['inputSchema']['properties'] as Map};
      for (final p in [
        tools['add_task']!, tools['update_task']!, //
        tools['bulk_create_tasks']!['tasks']['items']['properties'] as Map, tools['bulk_update_tasks']!['changes']['properties'] as Map,
      ]) {
        expect(p['alert_mode']['enum'], ['notification', 'alarm']);
        expect(p['location']['type'], ['object', 'null']);
        expect((p['location']['properties'] as Map).keys, containsAll(['name', 'lat', 'lng', 'radius_m', 'trigger']));
        expect(p['speak_title']['type'], 'boolean');
      }
    });

    test('the REST API takes and returns them', () async {
      final id = await rest(t, '/api/v1/tasks', {'title': 'From a script', 'location': ramada, 'alert_mode': 'alarm'});
      final r = await api(Request('GET', Uri.parse('http://localhost/api/v1/tasks/$id'), headers: {'x-forwarded-for': '1.2.3.4', 'authorization': 'Bearer $t'}));
      final view = jsonDecode(await r.readAsString()) as Map;
      expect([view['location'], view['alert_mode'], view['speak_title']], [ramada, 'alarm', false]);
      final quick = await rest(t, '/api/v1/quick-add', {'text': 'Quick', 'location': ramada, 'alert_mode': 'alarm'});
      expect(((await run(t, 'get_task', {'task_id': quick}))['task'] as Map)['alert_mode'], 'alarm');
    });
  });
}
