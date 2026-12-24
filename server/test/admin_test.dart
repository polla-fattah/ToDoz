import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:taskflow_server/api.dart';
import 'package:taskflow_server/server.dart' show buildRunner;
import 'package:taskflow_server/store.dart';
import 'package:test/test.dart';

/// The People page of the web client: who may use it, and what it can do.
void main() {
  late Store store;
  late Handler api;
  late DateTime now;
  late Account alice; // the admin
  late Account bob;
  late String adminToken; // alice, signed in through the web page

  /// A sign-in the way the web page makes one.
  String browserToken(Account who) {
    final r = store.redeemInviteForApiToken(store.createInvite(who.id), 'Web browser 2026-12-19')!;
    return r.token;
  }

  setUp(() {
    now = DateTime.utc(2026, 12, 19, 12);
    store = Store.open(':memory:', clock: () => now);
    api = buildApi(store, config: const ApiConfig(trustProxy: true), clock: () => now);
    alice = store.createUser('Alice');
    bob = store.createUser('Bob');
    store.setAdmin(alice.id, true);
    adminToken = browserToken(alice);
  });
  tearDown(() => store.close());

  Future<({int status, Map<String, String> headers, List<int> bytes})> raw(String method, String path, {Object? body, String? token}) async {
    final request = Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'x-forwarded-for': '1.2.3.4',
        if (token != null) 'authorization': 'Bearer $token',
        if (body != null) 'content-type': 'application/json',
      },
      body: body == null ? null : jsonEncode(body),
    );
    final response = await api(request);
    final bytes = <int>[];
    await for (final part in response.read()) {
      bytes.addAll(part);
    }
    return (status: response.statusCode, headers: response.headers, bytes: bytes);
  }

  Future<({int status, Map<String, Object?> json})> call(String method, String path, {Object? body, String? token}) async {
    final r = await raw(method, path, body: body, token: token);
    final text = utf8.decode(r.bytes);
    return (status: r.status, json: text.isEmpty ? <String, Object?>{} : jsonDecode(text) as Map<String, Object?>);
  }

  Future<Map<String, Object?>> person(String id) async {
    final r = await call('GET', '/v1/admin/people', token: adminToken);
    return (r.json['people'] as List).cast<Map<String, Object?>>().firstWhere((p) => p['id'] == id);
  }

  group('who may use it', () {
    test('nobody without a token', () async {
      expect((await call('GET', '/v1/admin/people')).status, 401);
    });

    test('a person who is not an admin is refused, even on the web page', () async {
      final r = await call('GET', '/v1/admin/people', token: browserToken(bob));
      expect(r.status, 403);
      expect(r.json['error'], 'not_admin');
    });

    test('an admin\'s token for scripts or assistants is refused too', () async {
      final script = store.createApiToken(alice.id, 'my script').token;
      expect((await call('GET', '/v1/admin/people', token: script)).status, 403);
      expect((await call('POST', '/v1/admin/people', token: script, body: {'name': 'Eve'})).status, 403);
      expect((await raw('GET', '/v1/admin/backup', token: script)).status, 403);
    });

    test('a device token from the apps is not an API token, so it is refused', () async {
      final code = store.createInvite(alice.id);
      final device = store.redeemInvite(code, 'Phone')!.token;
      expect((await call('GET', '/v1/admin/people', token: device)).status, 401);
    });

    test('the page can ask whether to show People: yes only for an admin on the web page', () async {
      expect((await call('GET', '/v1/admin/status')).status, 401);
      expect((await call('GET', '/v1/admin/status', token: adminToken)).json['admin'], true);
      expect((await call('GET', '/v1/admin/status', token: browserToken(bob))).json['admin'], false);
      expect((await call('GET', '/v1/admin/status', token: store.createApiToken(alice.id, 'script').token)).json['admin'], false);
    });

    test('taking admin away takes the page away at once', () async {
      expect((await call('GET', '/v1/admin/people', token: adminToken)).status, 200);
      store.setAdmin(alice.id, false);
      expect((await call('GET', '/v1/admin/people', token: adminToken)).status, 403);
    });
  });

  group('web browsers are listed with the devices', () {
    test('a person sees their browsers, not their script tokens, and can sign one out', () async {
      browserToken(bob);
      store.createApiToken(bob.id, 'my script');
      final phone = store.redeemInvite(store.createInvite(bob.id), 'Pixel')!.token;
      final browsers = ((await call('GET', '/v1/me', token: phone)).json['browsers'] as List).cast<Map<String, Object?>>();
      expect(browsers.single['name'], 'Web browser 2026-12-19');
      expect(browsers.single['lastSeen'], isNull);
      expect((await call('DELETE', '/v1/api-tokens/${browsers.single['id']}', token: phone)).status, 204);
      expect((await call('GET', '/v1/me', token: phone)).json['browsers'], isEmpty);
    });

    test('the admin sees them under each person and can sign one out, but no script token', () async {
      final web = browserToken(bob);
      final script = store.createApiToken(bob.id, 'my script');
      final listed = ((await person(bob.id))['browsers'] as List).cast<Map<String, Object?>>();
      expect(listed.single['name'], 'Web browser 2026-12-19');
      final path = '/v1/admin/people/${bob.id}/browsers';
      expect((await raw('DELETE', '$path/${script.id}', token: adminToken)).status, 404);
      expect((await raw('DELETE', '$path/${listed.single['id']}', token: adminToken)).status, 204);
      expect((await person(bob.id))['browsers'], isEmpty);
      expect((await call('GET', '/api/v1/tasks', token: web)).status, 401);
      expect((await call('GET', '/api/v1/tasks', token: script.token)).status, 200);
    });
  });

  group('the list and the numbers', () {
    test('shows each person with tasks, storage, devices and sign-ins', () async {
      final bobsScript = store.createApiToken(bob.id, 'script').token;
      for (final title in ['one', 'two', 'three']) {
        expect((await call('POST', '/api/v1/tasks', token: bobsScript, body: {'title': title})).status, 201);
      }
      final first = await call('GET', '/api/v1/tasks', token: bobsScript);
      final id = ((first.json['tasks'] as List).first as Map)['id'];
      expect((await call('POST', '/api/v1/tasks/$id/close', token: bobsScript, body: {})).status, 200);
      store.redeemInvite(store.createInvite(bob.id), 'Pixel');

      final r = await call('GET', '/v1/admin/people', token: adminToken);
      expect(r.status, 200);
      expect(r.json['you'], alice.id);
      final b = await person(bob.id);
      expect(b['name'], 'Bob');
      expect(b['isAdmin'], false);
      expect(b['openTasks'], 2);
      expect(b['completedTasks'], 1);
      expect(b['storageBytes'], 0);
      expect((b['devices'] as List).single, containsPair('name', 'Pixel'));
      final a = await person(alice.id);
      expect(a['isAdmin'], true);
    });

    test('adds up the whole server', () async {
      final bobsScript = store.createApiToken(bob.id, 'script').token;
      await call('POST', '/api/v1/tasks', token: bobsScript, body: {'title': 'x'});
      store.redeemInvite(store.createInvite(bob.id), 'Pixel');
      final server = (await call('GET', '/v1/admin/people', token: adminToken)).json['server'] as Map;
      expect(server['people'], 2);
      expect(server['openTasks'], 1);
      expect(server['activeDevices'], 1);
      expect(server['databaseBytes'], greaterThan(0));
    });
  });

  group('adding and renaming', () {
    test('adds a person, who has no devices and no tasks yet', () async {
      final r = await call('POST', '/v1/admin/people', token: adminToken, body: {'name': 'Carol'});
      expect(r.status, 201);
      final p = r.json['person'] as Map;
      expect(p['name'], 'Carol');
      expect(p['devices'], isEmpty);
      expect(store.findUser('Carol'), isNotNull);
    });

    test('refuses a name that is taken or not allowed', () async {
      expect((await call('POST', '/v1/admin/people', token: adminToken, body: {'name': 'bob'})).status, 409);
      expect((await call('POST', '/v1/admin/people', token: adminToken, body: {'name': '<script>'})).status, 409);
      expect((await call('POST', '/v1/admin/people', token: adminToken, body: {'name': 5})).status, 400);
    });

    test('renames a person, but not to a name somebody has', () async {
      final ok = await call('POST', '/v1/admin/people/${bob.id}', token: adminToken, body: {'name': 'Robert'});
      expect(ok.status, 200);
      expect((ok.json['person'] as Map)['name'], 'Robert');
      expect((await call('POST', '/v1/admin/people/${bob.id}', token: adminToken, body: {'name': 'alice'})).status, 409);
      expect((await call('POST', '/v1/admin/people/nobody', token: adminToken, body: {'name': 'X'})).status, 404);
    });
  });

  group('codes, and lost access', () {
    test('makes a one-time code that signs the person in once', () async {
      final r = await call('POST', '/v1/admin/people/${bob.id}/invite', token: adminToken);
      expect(r.status, 200);
      final code = r.json['code'] as String;
      expect(code, matches(RegExp(r'^[A-Z0-9]{4}-[A-Z0-9]{4}$')));
      expect(r.json['minutes'], 10);
      expect(r.json['expiresAt'], now.add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000);

      final first = await call('POST', '/v1/pair', body: {'code': code, 'deviceName': 'New phone'});
      expect(first.status, 200);
      expect(first.json['userName'], 'Bob');
      expect((await call('POST', '/v1/pair', body: {'code': code, 'deviceName': 'Again'})).status, 401);
    });

    test('a code can last an hour, a day or a week, and then it ends', () async {
      final r = await call('POST', '/v1/admin/people/${bob.id}/invite', token: adminToken, body: {'minutes': 10080});
      expect(r.status, 200);
      final code = r.json['code'] as String;
      now = now.add(const Duration(days: 6));
      expect(store.redeemInvite(code, 'Phone'), isNotNull);

      final second = (await call('POST', '/v1/admin/people/${bob.id}/invite', token: adminToken, body: {'minutes': 60})).json['code'] as String;
      now = now.add(const Duration(minutes: 61));
      expect(store.redeemInvite(second, 'Phone'), isNull);
    });

    test('refuses any other length, and an unknown person', () async {
      expect((await call('POST', '/v1/admin/people/${bob.id}/invite', token: adminToken, body: {'minutes': 100000})).status, 400);
      expect((await call('POST', '/v1/admin/people/${bob.id}/invite', token: adminToken, body: {'minutes': 5})).status, 400);
      expect((await call('POST', '/v1/admin/people/nobody/invite', token: adminToken)).status, 404);
    });

    test('lost access: signs every device and sign-in out, and cancels unused codes', () async {
      final phone = store.redeemInvite(store.createInvite(bob.id), 'Phone')!.token;
      final laptop = store.redeemInvite(store.createInvite(bob.id), 'Laptop')!.token;
      final web = browserToken(bob);
      final script = store.createApiToken(bob.id, 'script').token;
      final unused = store.createInvite(bob.id);

      final r = await call('POST', '/v1/admin/people/${bob.id}/sign-out-all', token: adminToken);
      expect(r.status, 200);
      expect(r.json['devices'], 2);
      expect(r.json['tokens'], 2);

      expect(store.authenticate(phone), isNull);
      expect(store.authenticate(laptop), isNull);
      expect(store.authenticateApiToken(web), isNull);
      expect(store.authenticateApiToken(script), isNull);
      expect(store.redeemInvite(unused, 'Phone'), isNull);

      // A new code then works, and the data is still there.
      final code = (await call('POST', '/v1/admin/people/${bob.id}/invite', token: adminToken)).json['code'] as String;
      expect((await call('POST', '/v1/pair', body: {'code': code, 'deviceName': 'New phone'})).status, 200);
    });

    test('an admin cannot sign themselves out this way', () async {
      final r = await call('POST', '/v1/admin/people/${alice.id}/sign-out-all', token: adminToken);
      expect(r.status, 409);
      expect(store.authenticateApiToken(adminToken), isNotNull);
    });

    test('signs one device out', () async {
      final phone = store.redeemInvite(store.createInvite(bob.id), 'Phone')!;
      final r = await raw('DELETE', '/v1/admin/people/${bob.id}/devices/${phone.deviceId}', token: adminToken);
      expect(r.status, 204);
      expect(store.authenticate(phone.token), isNull);
      expect((await raw('DELETE', '/v1/admin/people/${bob.id}/devices/${phone.deviceId}', token: adminToken)).status, 404);
      // It must belong to that person.
      final other = store.redeemInvite(store.createInvite(alice.id), 'Tablet')!;
      expect((await raw('DELETE', '/v1/admin/people/${bob.id}/devices/${other.deviceId}', token: adminToken)).status, 404);
      expect(store.authenticate(other.token), isNotNull);
    });
  });

  group('deleting a person', () {
    test('needs their name typed, and removes them and their sign-ins', () async {
      final phone = store.redeemInvite(store.createInvite(bob.id), 'Phone')!.token;
      expect((await call('POST', '/v1/admin/people/${bob.id}/delete', token: adminToken, body: {'confirm': 'nope'})).status, 400);
      expect(store.findUser('Bob'), isNotNull);
      expect((await raw('POST', '/v1/admin/people/${bob.id}/delete', token: adminToken, body: {'confirm': 'Bob'})).status, 204);
      expect(store.findUser('Bob'), isNull);
      expect(store.authenticate(phone), isNull);
      expect((await call('GET', '/v1/admin/people', token: adminToken)).status, 200);
    });

    test('never yourself, and never an admin', () async {
      expect((await call('POST', '/v1/admin/people/${alice.id}/delete', token: adminToken, body: {'confirm': 'Alice'})).status, 409);
      store.setAdmin(bob.id, true);
      expect((await call('POST', '/v1/admin/people/${bob.id}/delete', token: adminToken, body: {'confirm': 'Bob'})).status, 409);
      expect(store.findUser('Bob'), isNotNull);
    });
  });

  group('the backup', () {
    test('is a real, readable copy of the database', () async {
      final bobsScript = store.createApiToken(bob.id, 'script').token;
      await call('POST', '/api/v1/tasks', token: bobsScript, body: {'title': 'keep me'});
      final r = await raw('GET', '/v1/admin/backup', token: adminToken);
      expect(r.status, 200);
      expect(r.headers['content-disposition'], 'attachment; filename="todoz-backup-2026-12-19.sqlite"');
      expect(r.headers['content-type'], 'application/octet-stream');
      expect(r.headers['content-length'], '${r.bytes.length}');
      expect(String.fromCharCodes(r.bytes.take(15)), 'SQLite format 3');
    });

    test('a person who is not an admin cannot take it', () async {
      expect((await raw('GET', '/v1/admin/backup', token: browserToken(bob))).status, 403);
    });

    test('is limited to a few a minute', () async {
      for (var i = 0; i < 5; i++) {
        expect((await raw('GET', '/v1/admin/backup', token: adminToken)).status, 200);
      }
      expect((await raw('GET', '/v1/admin/backup', token: adminToken)).status, 429);
    });
  });

  group('the store', () {
    test('a new person is not an admin; admin can be given and taken away', () {
      final c = store.createUser('Carol');
      expect(store.isAdmin(c.id), false);
      expect(store.setAdmin(c.id, true), true);
      expect(store.isAdmin(c.id), true);
      expect(store.setAdmin(c.id, false), true);
      expect(store.isAdmin(c.id), false);
      expect(store.setAdmin('nobody', true), false);
    });

    test('only sign-ins made by the web page count as browser sign-ins', () {
      final web = store.redeemInviteForApiToken(store.createInvite(bob.id), 'Web browser x')!;
      final script = store.createApiToken(bob.id, 'ci script');
      expect(store.isBrowserToken(web.tokenId), true);
      expect(store.isBrowserToken(script.id), false);
    });

    test('an existing database from before admins opens, keeps its people, and has nobody as admin', () {
      final dir = Directory.systemTemp.createTempSync('todoz-migrate-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}${Platform.pathSeparator}old.sqlite';
      final first = Store.open(path);
      final carol = first.createUser('Carol');
      first.close();
      // Turn it back into a version-4 database: no is_admin column.
      final raw = sqlite3.open(path);
      raw.execute('ALTER TABLE users DROP COLUMN is_admin');
      raw.execute('DROP TABLE admin_logins; DROP TABLE admin_sessions');
      raw.execute('PRAGMA user_version = 4');
      raw.close();

      final reopened = Store.open(path);
      addTearDown(reopened.close);
      expect(reopened.findUser('Carol')?.id, carol.id);
      expect(reopened.isAdmin(carol.id), false);
      expect(reopened.setAdmin(carol.id, true), true);
      expect(reopened.isAdmin(carol.id), true);
    });
  });

  group('the command line', () {
    test('user admin gives and takes away admin', () async {
      final dir = Directory.systemTemp.createTempSync('todoz-cli-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}${Platform.pathSeparator}cli.sqlite';
      Store.open(path)
        ..createUser('Dana')
        ..close();

      expect(await buildRunner().run(['--db', path, 'user', 'admin', 'Dana']), 0);
      var s = Store.open(path);
      expect(s.isAdmin(s.findUser('Dana')!.id), true);
      s.close();

      expect(await buildRunner().run(['--db', path, 'user', 'admin', 'Dana', '--remove']), 0);
      s = Store.open(path);
      expect(s.isAdmin(s.findUser('Dana')!.id), false);
      s.close();

      expect(await buildRunner().run(['--db', path, 'user', 'admin', 'Nobody']), 1);
    });
  });
}
