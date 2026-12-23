import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:taskflow_server/api.dart';
import 'package:taskflow_server/passwords.dart';
import 'package:taskflow_server/server.dart' show buildRunner;
import 'package:taskflow_server/store.dart';
import 'package:test/test.dart';

/// The users-admin page at /admin: email and password, for admins only. It sits beside the codes and tokens and
/// changes none of them.
const cheap = PasswordCost(memoryKiB: 64, iterations: 1);
const password = 'correct horse battery';

void main() {
  group('password hashing', () {
    // Both values come from argon2-cffi, an independent implementation.
    test('is standard argon2id, so it can be checked by other tools', () async {
      expect(await verifyPassword(password, r'$argon2id$v=19$m=64,t=1,p=1$c29tZXNhbHQxMjM0NTY3OA$bH+kGuewDq9DAPjDN5OGN0CeLFEXtpnENjq2nGPqNYs'), isTrue);
      expect(await verifyPassword(password, r'$argon2id$v=19$m=19456,t=2,p=1$c29tZXNhbHQxMjM0NTY3OA$TF2s+BxXXkq+AjpBEgc5wHOhZK9bDkPqMKd49TXum2g'), isTrue);
    });

    test('salts every hash, uses the slow settings, and never holds the password', () async {
      final a = await hashPassword(password);
      final b = await hashPassword(password);
      expect(a, startsWith(r'$argon2id$v=19$m=19456,t=2,p=1$'));
      expect(a, isNot(b));
      expect(a, isNot(contains(password)));
      expect(await verifyPassword(password, a), isTrue);
      expect(await verifyPassword('$password ', a), isFalse);
    });

    test('the stand-in for an unknown email costs a real check and matches nothing', () async {
      final nobody = unmatchableHash(const PasswordCost());
      expect(nobody, startsWith(r'$argon2id$v=19$m=19456,t=2,p=1$'));
      final watch = Stopwatch()..start();
      expect(await verifyPassword(password, nobody), isFalse);
      expect(watch.elapsedMilliseconds, greaterThan(20), reason: 'it was hashed, not rejected as malformed');
    });

    test('a damaged or foreign hash matches nothing', () async {
      for (final bad in ['', 'plain', r'$2b$10$abcdefghijklmnopqrstuv', r'$argon2id$v=19$m=999999999,t=1,p=1$c29tZXNhbHQ$aaaa']) {
        expect(await verifyPassword(password, bad), isFalse, reason: bad);
      }
    });
  });

  late Store store;
  late Handler api;
  late DateTime now;
  late Account alice; // the admin, who signs in with email and password
  late Account bob;
  late List<String> log;
  late String aliceHash;

  setUpAll(() async => aliceHash = await hashPassword(password, cost: cheap));

  Handler build({bool web = true}) => buildApi(
        store,
        config: ApiConfig(trustProxy: true, webClient: web, passwordCost: cheap),
        clock: () => now,
        log: log.add,
      );

  setUp(() {
    now = DateTime.utc(2026, 12, 23, 9);
    log = [];
    store = Store.open(':memory:', clock: () => now);
    api = build();
    alice = store.createUser('Alice');
    bob = store.createUser('Bob');
    store.setAdmin(alice.id, true);
    store.setAdminLogin(alice.id, 'alice@example.com', aliceHash);
  });
  tearDown(() => store.close());

  Future<({int status, Map<String, String> headers, Map<String, Object?> json})> call(
    String method,
    String path, {
    Object? body,
    String? cookie,
    String? token,
    bool header = true,
    String ip = '1.2.3.4',
  }) async {
    final response = await api(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'x-forwarded-for': ip,
        if (header) 'x-todoz-admin': '1',
        'cookie': ?cookie,
        if (token != null) 'authorization': 'Bearer $token',
        if (body != null) 'content-type': 'application/json',
      },
      body: body == null ? null : jsonEncode(body),
    ));
    final text = await response.readAsString();
    final isJson = response.headers['content-type']?.startsWith('application/json') ?? false;
    return (status: response.statusCode, headers: response.headers, json: isJson && text.isNotEmpty ? jsonDecode(text) as Map<String, Object?> : <String, Object?>{});
  }

  Future<({int status, Map<String, String> headers, Map<String, Object?> json})> login(String email, String pass, {String ip = '1.2.3.4'}) =>
      call('POST', '/admin/api/login', body: {'email': email, 'password': pass}, ip: ip);

  Future<String> signIn() async {
    final r = await login('alice@example.com', password);
    expect(r.status, 200, reason: '${r.json}');
    return r.headers['set-cookie']!.split(';').first;
  }

  group('signing in', () {
    test('the right email and password give a locked-down, short-lived cookie', () async {
      final r = await login('Alice@Example.com', password);
      expect(r.status, 200);
      expect(r.json, {'name': 'Alice', 'email': 'alice@example.com'});
      final cookie = r.headers['set-cookie']!;
      expect(cookie, matches(RegExp(r'^todoz_admin=[A-Za-z0-9_-]{40,};')));
      for (final part in ['HttpOnly', 'Secure', 'SameSite=Strict', 'Path=/admin', 'Max-Age=28800']) {
        expect(cookie, contains(part));
      }
    });

    test('a wrong password, an unknown email and a person who is not an admin all get the same answer', () async {
      store.setAdmin(bob.id, true);
      store.setAdminLogin(bob.id, 'bob@example.com', aliceHash);
      store.db.execute('UPDATE users SET is_admin = 0 WHERE id = ?', [bob.id]);
      final wrong = await login('alice@example.com', 'not the password', ip: '1.0.0.1');
      final unknown = await login('nobody@example.com', password, ip: '1.0.0.2');
      final notAdmin = await login('bob@example.com', password, ip: '1.0.0.3');
      for (final r in [wrong, unknown, notAdmin]) {
        expect(r.status, 401);
        expect(r.json, wrong.json);
        expect(r.headers, isNot(contains('set-cookie')));
      }
      expect(wrong.json['error'], 'bad_login');
    });

    test('needs the page\'s own header, so another site cannot post a sign-in', () async {
      final r = await call('POST', '/admin/api/login', body: {'email': 'alice@example.com', 'password': password}, header: false);
      expect(r.status, 403);
      expect(r.headers, isNot(contains('set-cookie')));
    });

    test('a body without the two fields is refused', () async {
      expect((await call('POST', '/admin/api/login', body: {'email': 'alice@example.com'})).status, 400);
      expect((await call('POST', '/admin/api/login', body: {'email': 1, 'password': 2})).status, 400);
    });

    test('five wrong tries lock that email for a while, from any address', () async {
      for (var i = 0; i < 5; i++) {
        expect((await login('alice@example.com', 'wrong password $i', ip: '2.0.0.$i')).status, 401);
      }
      final locked = await login('alice@example.com', password, ip: '2.0.0.9');
      expect(locked.status, 429);
      expect(locked.headers['retry-after'], '900');
      now = now.add(const Duration(minutes: 16));
      expect((await login('alice@example.com', password, ip: '2.0.0.9')).status, 200);
    });

    test('five wrong tries lock that address, whatever the email', () async {
      for (var i = 0; i < 5; i++) {
        expect((await login('guess$i@example.com', password)).status, 401);
      }
      expect((await login('alice@example.com', password)).status, 429);
      expect((await login('alice@example.com', password, ip: '3.0.0.1')).status, 200);
    });

    test('the address counted is the one the proxy added last, not one the caller typed in front of it', () async {
      for (var i = 0; i < 5; i++) {
        expect((await login('guess$i@example.com', password, ip: '10.0.0.$i, 9.9.9.9')).status, 401);
      }
      expect((await login('alice@example.com', password, ip: '10.0.0.99, 9.9.9.9')).status, 429);
    });

    test('many tries at the same moment cannot outrun the lock', () async {
      final all = await Future.wait([for (var i = 0; i < 12; i++) login('alice@example.com', 'wrong $i', ip: '4.0.0.$i')]);
      expect(all.where((r) => r.status == 401).length, lessThanOrEqualTo(5));
      expect(all.where((r) => r.status == 429).length, greaterThanOrEqualTo(7));
    });

    test('signing in rightly clears the count', () async {
      for (var round = 0; round < 2; round++) {
        for (var i = 0; i < 4; i++) {
          expect((await login('alice@example.com', 'wrong')).status, 401);
        }
        expect((await login('alice@example.com', password)).status, 200);
      }
    });

    test('the password is never written to the log', () async {
      await login('alice@example.com', password);
      await login('alice@example.com', 'another secret phrase');
      expect(log, isNotEmpty);
      expect(log.join('\n'), isNot(contains('correct horse')));
      expect(log.join('\n'), isNot(contains('another secret')));
    });
  });

  group('the session', () {
    test('lists people and makes a code, also for yourself, which signs in the usual way', () async {
      final cookie = await signIn();
      final people = await call('GET', '/admin/api/people', cookie: cookie);
      expect(people.status, 200);
      expect(people.json['you'], alice.id);

      final code = (await call('POST', '/admin/api/people/${alice.id}/invite', cookie: cookie)).json['code'] as String;
      final web = await call('POST', '/web/login', body: {'code': code});
      expect(web.status, 200);
      expect(web.json['userName'], 'Alice');
    });

    test('adds, renames and deletes people', () async {
      final cookie = await signIn();
      final added = await call('POST', '/admin/api/people', cookie: cookie, body: {'name': 'Carol'});
      expect(added.status, 201);
      final id = (added.json['person'] as Map)['id'];
      expect((await call('POST', '/admin/api/people/$id', cookie: cookie, body: {'name': 'Caro'})).status, 200);
      expect((await call('POST', '/admin/api/people/$id/delete', cookie: cookie, body: {'confirm': 'Caro'})).status, 204);
      expect(store.findUser('Caro'), isNull);
    });

    test('says who is signed in, or that nobody is', () async {
      expect((await call('GET', '/admin/api/session')).status, 401);
      final cookie = await signIn();
      expect((await call('GET', '/admin/api/session', cookie: 'other=1; $cookie')).json, {'name': 'Alice', 'email': 'alice@example.com'});
    });

    test('nothing works without the cookie, with a made-up one, or without the page\'s header', () async {
      final cookie = await signIn();
      expect((await call('GET', '/admin/api/people')).status, 401);
      expect((await call('GET', '/admin/api/people', cookie: 'todoz_admin=${'x' * 43}')).status, 401);
      expect((await call('GET', '/admin/api/people', cookie: cookie, header: false)).status, 403);
      expect((await call('POST', '/admin/api/people/${bob.id}/invite', cookie: cookie, header: false)).status, 403);
    });

    test('the cookie is only for /admin, and tokens do not work there', () async {
      final cookie = await signIn();
      expect((await call('GET', '/v1/admin/people', cookie: cookie)).status, 401);
      expect((await call('GET', '/api/v1/tasks', cookie: cookie)).status, 401);
      final web = store.redeemInviteForApiToken(store.createInvite(alice.id), 'Web browser x')!.token;
      expect((await call('GET', '/admin/api/people', token: web)).status, 401);
      expect((await call('GET', '/v1/admin/people', token: web)).status, 200);
    });

    test('ends after half an hour without use', () async {
      final cookie = await signIn();
      now = now.add(const Duration(minutes: 29));
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 200);
      now = now.add(const Duration(minutes: 31));
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 401);
    });

    test('ends after eight hours however busy', () async {
      final cookie = await signIn();
      for (var i = 0; i < 23; i++) {
        now = now.add(const Duration(minutes: 20));
        expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 200);
      }
      now = now.add(const Duration(minutes: 21));
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 401);
    });

    test('signing out ends it and clears the cookie', () async {
      final cookie = await signIn();
      final out = await call('POST', '/admin/api/logout', cookie: cookie);
      expect(out.status, 204);
      expect(out.headers['set-cookie'], contains('Max-Age=0'));
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 401);
    });

    test('a new password ends it', () async {
      final cookie = await signIn();
      store.setAdminLogin(alice.id, 'alice@example.com', aliceHash);
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 401);
    });

    test('taking admin away ends it and removes the password sign-in for good', () async {
      final cookie = await signIn();
      store.setAdmin(alice.id, false);
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 401);
      store.setAdmin(alice.id, true);
      expect((await login('alice@example.com', password)).status, 401);
    });

    test('signing a person out everywhere ends their admin session too', () async {
      final cookie = await signIn();
      store.signOutEverywhere(alice.id);
      expect((await call('GET', '/admin/api/session', cookie: cookie)).status, 401);
    });
  });

  group('the page', () {
    test('is served at /admin, kept out of frames, caches and search results', () async {
      final r = await api(Request('GET', Uri.parse('http://localhost/admin')));
      expect(r.statusCode, 200);
      expect(r.headers['content-type'], startsWith('text/html'));
      expect(r.headers['cache-control'], 'no-store');
      expect(r.headers['x-frame-options'], 'DENY');
      expect(r.headers['content-security-policy'], contains("script-src 'self';"));
      expect(await r.readAsString(), contains('noindex'));
    });

    test('is switched off along with the web app', () async {
      api = build(web: false);
      expect((await api(Request('GET', Uri.parse('http://localhost/admin')))).statusCode, 404);
      expect((await login('alice@example.com', password)).status, 404);
      expect((await call('GET', '/admin/api/people')).status, 404);
    });
  });

  group('the database', () {
    test('an email belongs to one person only, and must look like one', () {
      store.setAdmin(bob.id, true);
      expect(() => store.setAdminLogin(bob.id, 'ALICE@example.com', aliceHash), throwsArgumentError);
      expect(() => store.setAdminLogin(bob.id, 'not an email', aliceHash), throwsArgumentError);
    });

    test('an existing database opens with everyone and their devices as they were', () {
      final dir = Directory.systemTemp.createTempSync('todoz-migrate-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}${Platform.pathSeparator}old.sqlite';
      final first = Store.open(path);
      final carol = first.createUser('Carol');
      first.setAdmin(carol.id, true);
      final phone = first.redeemInvite(first.createInvite(carol.id), 'Phone')!.token;
      first.close();
      final raw = sqlite3.open(path);
      raw.execute('DROP TABLE admin_logins; DROP TABLE admin_sessions; PRAGMA user_version = 5');
      raw.close();

      final reopened = Store.open(path);
      addTearDown(reopened.close);
      expect(reopened.isAdmin(carol.id), true);
      expect(reopened.authenticate(phone)?.userId, carol.id);
      expect(reopened.adminEmail(carol.id), isNull);
      reopened.setAdminLogin(carol.id, 'carol@example.com', aliceHash);
      expect(reopened.adminEmail(carol.id), 'carol@example.com');
    });
  });

  group('the command line', () {
    late Directory dir;
    late String path;
    late List<String> typed;
    late List<String> prompts;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('todoz-pw-');
      path = '${dir.path}${Platform.pathSeparator}cli.sqlite';
      final s = Store.open(path);
      s.setAdmin(s.createUser('Dana').id, true);
      s.createUser('Eve');
      s.close();
      typed = [];
      prompts = [];
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<int?> run(List<String> args) => buildRunner(readSecret: (prompt) {
          prompts.add(prompt);
          return typed.isEmpty ? null : typed.removeAt(0);
        }).run(['--db', path, 'user', 'password', ...args]);

    Future<bool> works(String email, String pass) async {
      final s = Store.open(path);
      final found = s.adminLogin(email);
      s.close();
      return found != null && await verifyPassword(pass, found.passwordHash);
    }

    test('asks for the password twice and sets it, then can reset it keeping the email', () async {
      typed = ['first long password', 'first long password'];
      expect(await run(['Dana', '--email', 'dana@example.com']), 0);
      expect(prompts, hasLength(2));
      expect(await works('dana@example.com', 'first long password'), isTrue);

      typed = ['second long password', 'second long password'];
      expect(await run(['Dana']), 0);
      expect(await works('dana@example.com', 'second long password'), isTrue);
      expect(await works('dana@example.com', 'first long password'), isFalse);
    });

    test('refuses a mismatch, a short password, and no typing at all', () async {
      typed = ['first long password', 'first long passwore'];
      expect(await run(['Dana', '--email', 'dana@example.com']), 1);
      typed = ['short', 'short'];
      expect(await run(['Dana', '--email', 'dana@example.com']), 1);
      typed = [];
      expect(await run(['Dana', '--email', 'dana@example.com']), 1);
      expect(await works('dana@example.com', 'short'), isFalse);
    });

    test('refuses someone who is not an admin, an unknown person, and a first time without an email', () async {
      typed = ['first long password', 'first long password'];
      expect(await run(['Eve', '--email', 'eve@example.com']), 1);
      expect(await run(['Nobody', '--email', 'n@example.com']), 1);
      expect(await run(['Dana']), 1);
      expect(prompts, isEmpty, reason: 'nothing is asked for when it cannot be used');
    });

    test('takes the password sign-in away again', () async {
      typed = ['first long password', 'first long password'];
      expect(await run(['Dana', '--email', 'dana@example.com']), 0);
      expect(await run(['Dana', '--remove']), 0);
      expect(await works('dana@example.com', 'first long password'), isFalse);
    });
  });
}
