/// The HTTP API (SRS 6.4). Every route except `/health` and `/v1/pair`
/// needs a device token; the user is always taken from that token.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:taskflow_core/sharing.dart';
import 'package:taskflow_core/sync.dart';

import 'blobs.dart';
import 'shares.dart';
import 'google_api.dart';
import 'google_sync.dart';
import 'hooks.dart';
import 'ical.dart';
import 'model.dart';
import 'rest.dart';
import 'web.dart';
import 'limits.dart';
import 'mcp.dart';
import 'passwords.dart';
import 'store.dart';

typedef LogSink = void Function(String line);

class ApiConfig {
  const ApiConfig({
    this.trustProxy = false,
    this.maxBodyBytes = 2 * 1024 * 1024,
    this.syncPerMinute = 120,
    this.pairPerMinute = 20,
    this.blobsPerMinute = 600,
    this.apiPerMinute = 300,
    this.inboundPerMinute = 60,
    this.feedPerMinute = 30,
    this.adminLoginPerMinute = 10,
    this.passwordCost = const PasswordCost(),
    this.allowPrivateWebhooks = false,
    this.webClient = true,
  });

  /// Read the caller's address from X-Forwarded-For. Only turn on behind a
  /// reverse proxy you control (Caddy), otherwise anyone can fake it.
  final bool trustProxy;
  final int maxBodyBytes;
  final int syncPerMinute;
  final int pairPerMinute;
  final int blobsPerMinute;
  final int apiPerMinute;
  final int inboundPerMinute;
  final int feedPerMinute;
  final int adminLoginPerMinute;

  /// How slow password hashing for /admin is (see passwords.dart).
  final PasswordCost passwordCost;

  /// Let webhooks call addresses on the server's own network (off by default: see hooks.dart).
  final bool allowPrivateWebhooks;

  /// Serve the web client at `/app` and `/admin` and allow signing in from a browser. Switch off with `--no-web`.
  final bool webClient;
}

class _HttpError implements Exception {
  _HttpError(this.status, this.code, this.message, {this.headers = const {}});
  final int status;
  final String code;
  final String message;
  final Map<String, String> headers;
}

Response _json(int status, Object? body, {Map<String, String> headers = const {}}) => Response(
      status,
      body: body == null ? null : jsonEncode(body),
      headers: {'content-type': 'application/json; charset=utf-8', ...headers},
    );

Response _error(_HttpError e) => _json(e.status, {'error': e.code, 'message': e.message}, headers: e.headers);

const confirmPhrase = 'DELETE MY DATA';

/// Text that came from outside, made safe to show on a plain page.
String _safe(String s) {
  final clean = s.replaceAll(RegExp(r'[<>&"\x27]'), '');
  return clean.length > 200 ? clean.substring(0, 200) : clean;
}

Handler buildApi(
  Store store, {
  ApiConfig config = const ApiConfig(),
  LogSink? log,
  RateLimiter? limiter,
  FailureLockout? lockout,
  BlobStore? blobs,
  GoogleApi? google,
  GoogleSyncer? googleSync,
  DateTime Function()? clock,
}) {
  final now = clock ?? DateTime.now;
  final limits = limiter ?? RateLimiter(clock: now);
  final locks = lockout ?? FailureLockout(clock: now);
  final router = Router();

  String clientIp(Request r) {
    if (config.trustProxy) {
      final fwd = r.headers['x-forwarded-for'];
      // The last entry is the one our own proxy wrote; anything before it is whatever the caller sent.
      if (fwd != null && fwd.isNotEmpty) return fwd.split(',').last.trim();
    }
    final info = r.context['shelf.io.connection_info'];
    return info is HttpConnectionInfo ? info.remoteAddress.address : 'unknown';
  }

  Future<Object?> readJson(Request r) async {
    final type = r.mimeType;
    if (type != 'application/json') throw _HttpError(415, 'unsupported_media_type', 'Send application/json');
    final declared = r.contentLength;
    if (declared != null && declared > config.maxBodyBytes) throw _HttpError(413, 'too_large', 'The request is too large');
    final chunks = <int>[];
    await for (final part in r.read()) {
      chunks.addAll(part);
      if (chunks.length > config.maxBodyBytes) throw _HttpError(413, 'too_large', 'The request is too large');
    }
    try {
      return jsonDecode(utf8.decode(chunks));
    } on FormatException {
      throw _HttpError(400, 'bad_json', 'The body is not valid JSON');
    }
  }

  DeviceInfo authenticate(Request r) {
    final header = r.headers['authorization'] ?? '';
    final match = RegExp(r'^Bearer ([A-Za-z0-9_-]{20,100})$').firstMatch(header);
    final device = match == null ? null : store.authenticate(match.group(1)!);
    if (device == null) throw _HttpError(401, 'unauthorized', 'This device is not signed in or was removed');
    if (!limits.allow('dev:${device.id}', limit: config.syncPerMinute, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '30'});
    }
    final who = r.context['who'];
    if (who is Map) who['device'] = device; // for the access log
    return device;
  }

  Handler authed(Future<Response> Function(Request, DeviceInfo) handler) => (Request request) async {
        final device = authenticate(request);
        return handler(request, device);
      };

  router.get('/health', (Request r) => _json(200, {'ok': true}));

  // --- pairing (SEC-2, SEC-8) ---------------------------------------------------

  router.post('/v1/pair', (Request r) async {
    final ip = clientIp(r);
    if (locks.isLocked('pair:$ip') ||
        !limits.allow('pairip:$ip', limit: config.pairPerMinute, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'locked', 'Too many attempts. Wait 15 minutes and try again.', headers: {'retry-after': '900'});
    }
    final body = await readJson(r);
    if (body is! Map || body['code'] is! String) throw _HttpError(400, 'bad_request', 'Send {"code": "...", "deviceName": "..."}');
    final name = body['deviceName'] is String ? body['deviceName'] as String : 'Device';
    final result = store.redeemInvite(body['code'] as String, name);
    if (result == null) {
      locks.recordFailure('pair:$ip');
      throw _HttpError(401, 'bad_code', 'That code is wrong, already used, or has expired');
    }
    locks.reset('pair:$ip');
    return _json(200, {'token': result.token, 'deviceId': result.deviceId, 'userName': result.userName, 'userId': result.userId});
  });

  // --- the web client (online only): a page, and a sign-in that gives it an API token -----------

  if (config.webClient) {
    router.get('/', (Request r) => Response.found('/app'));
    router.get('/app', (Request r) => webIndexResponse());
    router.get('/app/', (Request r) => webIndexResponse());
    router.get('/app/assets/<file>', (Request r, String file) => webAssetResponse(file));
    router.get('/app/<file>', (Request r, String file) => webIconResponse(file));

    router.post('/web/login', (Request r) async {
      final ip = clientIp(r);
      if (locks.isLocked('pair:$ip') ||
          !limits.allow('pairip:$ip', limit: config.pairPerMinute, window: const Duration(minutes: 1))) {
        throw _HttpError(429, 'locked', 'Too many attempts. Wait 15 minutes and try again.', headers: {'retry-after': '900'});
      }
      final body = await readJson(r);
      if (body is! Map || body['code'] is! String) throw _HttpError(400, 'bad_request', 'Send {"code": "..."}');
      final name = body['name'] is String ? body['name'] as String : 'Web browser';
      final result = store.redeemInviteForApiToken(body['code'] as String, name.startsWith('Web browser') ? name : 'Web browser $name');
      if (result == null) {
        locks.recordFailure('pair:$ip');
        throw _HttpError(401, 'bad_code', 'That code is wrong, already used, or has expired');
      }
      locks.reset('pair:$ip');
      return _json(200, {'token': result.token, 'tokenId': result.tokenId, 'userName': result.userName});
    });
  }

  // --- sync ---------------------------------------------------------------------

  router.post('/v1/sync', authed((r, device) async {
    final SyncRequest req;
    try {
      req = SyncRequest.fromJson(await readJson(r));
    } on SyncFormatException catch (e) {
      throw _HttpError(400, 'bad_request', e.message);
    }
    store.applyChangesDetailed(device.userId, device.id, req.changes);
    final page = store.changesSince(device.userId, device.id, req.cursor, limit: req.limit);
    // An app from before a column existed would refuse the whole answer if it named it.
    return _json(200, SyncResponse(cursor: page.cursor, changes: [for (final c in page.changes) if (knowsColumn(req.schema, c.table, c.col)) c], more: page.more, shares: [for (final s in store.shares.infoFor(device.userId)) s.toJson()]).toJson());
  }));

  // --- the person and their devices ------------------------------------------------

  router.get('/v1/me', authed((r, device) async {
    final user = store.listUsers().firstWhere((u) => u.id == device.userId);
    return _json(200, {
      'user': {'name': user.name, 'id': user.id},
      'device': {'id': device.id, 'name': device.name},
      if (blobs != null) 'storage': {'usedBytes': blobs.usedBytes(device.userId), 'quotaBytes': blobs.quotaBytes, 'maxFileBytes': blobs.maxBytes},
      'browsers': store.listBrowsers(device.userId),
      'devices': [
        for (final d in store.listDevices(device.userId))
          {
            'id': d.id,
            'name': d.name,
            'createdAt': d.createdAt,
            'lastSeen': d.lastSeen,
            'current': d.id == device.id,
            'revoked': d.revoked,
          },
      ],
    });
  }));

  // The API token comes from the Authorization header, or (for MCP apps that cannot send one) from the address.
  RestAuth apiAuth(Request r, [String? urlToken]) {
    final header = r.headers['authorization'] ?? '';
    final match = RegExp(r'^Bearer (tf_[A-Za-z0-9_-]{20,100})$').firstMatch(header);
    final given = match?.group(1) ?? (urlToken != null && RegExp(r'^tf_[A-Za-z0-9_-]{20,100}$').hasMatch(urlToken) ? urlToken : null);
    final t = given == null ? null : store.authenticateApiToken(given);
    if (t == null) {
      // Wrong guesses at a secret address count against the caller's address like wrong pairing codes do.
      if (urlToken != null && !limits.allow('mcpbad:${clientIp(r)}', limit: 20, window: const Duration(minutes: 1))) {
        throw RestRefusal(429, 'slow_down', 'Too many requests', headers: {'retry-after': '60'});
      }
      throw RestRefusal(401, 'unauthorized', 'Send an API token: Authorization: Bearer tf_...');
    }
    if (!limits.allow('api:${t.tokenId}', limit: config.apiPerMinute, window: const Duration(minutes: 1))) {
      throw RestRefusal(429, 'slow_down', 'Too many requests', headers: {'retry-after': '30'});
    }
    final who = r.context['who'];
    if (who is Map) who['device'] = DeviceInfo(id: t.tokenId.padRight(8, '0'), userId: t.userId, name: 'api', createdAt: 0);
    return RestAuth(t.userId, t.tokenId, t.readOnly);
  }

  /// For routes that a signed-in app and the web page (or a script) both use: the caller's user id, and an id of their
  /// device or token to count requests by.
  ({String userId, String callerId, bool browser}) eitherAuth(Request r) {
    if (!(r.headers['authorization'] ?? '').startsWith('Bearer tf_')) {
      final device = authenticate(r);
      return (userId: device.userId, callerId: device.id, browser: false);
    }
    try {
      final t = apiAuth(r);
      if (t.readOnly && r.method != 'GET' && r.method != 'HEAD') throw RestRefusal(403, 'read_only', 'This token can only read');
      return (userId: t.userId, callerId: t.tokenId, browser: store.isBrowserToken(t.tokenId));
    } on RestRefusal catch (e) {
      throw _HttpError(e.status, e.code, e.message, headers: e.headers);
    }
  }

  // --- attachment files ---------------------------------------------------------------

  Handler forFiles(Future<Response> Function(Request, String userId, String callerId) handler) => (Request r) async {
        final caller = eitherAuth(r);
        return handler(r, caller.userId, caller.callerId);
      };

  BlobStore needBlobs() => blobs ?? (throw _HttpError(501, 'no_storage', 'This server is not set up to store files'));

  String blobHash(Request r) {
    final hash = r.params['hash'] ?? '';
    if (!isBlobHash(hash)) throw _HttpError(400, 'bad_hash', 'The name of a file is its SHA-256 in lower-case hex');
    return hash;
  }

  router.put('/v1/blobs/<hash>', forFiles((r, userId, callerId) async {
    final store = needBlobs();
    final hash = blobHash(r);
    final declared = r.contentLength;
    if (declared != null && declared > store.maxBytes) throw _HttpError(413, 'too_large', 'Files are limited to ${store.maxBytes ~/ (1024 * 1024)} MB');
    if (!limits.allow('blob:$callerId', limit: config.blobsPerMinute, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '30'});
    }
    try {
      final size = await store.put(userId, hash, r.read());
      return _json(201, {'size': size});
    } on BlobTooLarge catch (e) {
      throw _HttpError(413, 'too_large', 'Files are limited to ${e.limit ~/ (1024 * 1024)} MB');
    } on BlobQuotaExceeded {
      throw _HttpError(507, 'storage_full', 'Your storage on this server is full');
    } on BlobHashMismatch {
      throw _HttpError(422, 'hash_mismatch', 'The file does not match its name');
    }
  }));

  router.get('/v1/blobs/<hash>', forFiles((r, userId, _) async {
    final hash = blobHash(r);
    var file = needBlobs().open(userId, hash);
    // A file in a shared project lies with the member who attached it.
    if (file == null) {
      for (final member in store.shares.fileHolders(userId, hash)) {
        file ??= needBlobs().open(member, hash);
      }
    }
    if (file == null) throw _HttpError(404, 'not_found', 'No such file');
    return Response.ok(file.openRead(), headers: {'content-type': 'application/octet-stream', 'content-length': '${file.lengthSync()}'});
  }));

  router.add('HEAD', '/v1/blobs/<hash>', forFiles((r, userId, _) async {
    final size = needBlobs().size(userId, blobHash(r));
    if (size == null) return Response(404);
    return Response.ok(null, headers: {'content-length': '$size'});
  }));

  // --- shared projects (family sharing) ---------------------------------------------------------------

  T shareCall<T>(T Function() f) {
    try {
      return f();
    } on ShareError catch (e) {
      throw _HttpError(e.status, e.status == 404 ? 'not_found' : (e.status == 403 ? 'forbidden' : 'bad_request'), e.message);
    }
  }

  // The apps call these with their device's token, the web page with its own. A token made for scripts and assistants
  // can see who shares what, but not invite or remove people.
  Handler forSharing(Future<Response> Function(Request, String userId) handler) => (Request r) async {
        final caller = eitherAuth(r);
        if (r.method != 'GET' && !caller.browser && (r.headers['authorization'] ?? '').startsWith('Bearer tf_')) {
          throw _HttpError(403, 'forbidden', 'Sharing is managed in the apps or on the web page');
        }
        return handler(r, caller.userId);
      };

  router.get('/v1/shares', forSharing((r, userId) async => _json(200, {'me': userId, 'shares': [for (final s in store.shares.infoFor(userId)) s.toJson()]})));

  router.post('/v1/projects/<id>/invites', forSharing((r, userId) async {
    final body = await readJson(r);
    final role = body is Map ? ShareRole.parse(body['role'] as String?) : null;
    if (role == null || role == ShareRole.owner) throw _HttpError(400, 'bad_request', 'Send {"role": "admin" | "member" | "viewer"}');
    final code = shareCall(() => store.transaction(() => store.shares.createInvite(userId, r.params['id'] ?? '', role)));
    return _json(201, {'code': formatPairingCode(code), 'expiresInHours': Shares.inviteTtl.inHours, 'role': role.name});
  }));

  router.post('/v1/invites/redeem', forSharing((r, userId) async {
    final key = 'redeem:$userId';
    if (locks.isLocked(key)) throw _HttpError(429, 'locked', 'Too many wrong codes. Wait 15 minutes and try again.', headers: {'retry-after': '900'});
    final body = await readJson(r);
    if (body is! Map || body['code'] is! String) throw _HttpError(400, 'bad_request', 'Send {"code": "XXXX-XXXX"}');
    final joined = shareCall(() => store.transaction(() => store.shares.redeemInvite(userId, body['code'] as String)));
    if (joined == null) {
      locks.recordFailure(key);
      throw _HttpError(401, 'bad_code', 'That code is wrong, already used, or has expired');
    }
    locks.reset(key);
    return _json(200, {'projectId': joined.projectId, 'role': joined.role.name});
  }));

  router.post('/v1/projects/<id>/members/<user>', forSharing((r, userId) async {
    final body = await readJson(r);
    final role = body is Map ? ShareRole.parse(body['role'] as String?) : null;
    if (role == null || role == ShareRole.owner) throw _HttpError(400, 'bad_request', 'Send {"role": "admin" | "member" | "viewer"}');
    shareCall(() => store.transaction(() => store.shares.setRole(userId, r.params['id'] ?? '', r.params['user'] == 'me' ? userId : (r.params['user'] ?? ''), role)));
    return Response(204);
  }));

  router.delete('/v1/projects/<id>/members/<user>', forSharing((r, userId) async {
    final target = r.params['user'] == 'me' ? userId : (r.params['user'] ?? '');
    shareCall(() => store.transaction(() => store.shares.removeMember(userId, r.params['id'] ?? '', target)));
    return Response(204);
  }));

  router.delete('/v1/projects/<id>/share', forSharing((r, userId) async {
    shareCall(() => store.transaction(() => store.shares.stopSharing(userId, r.params['id'] ?? '')));
    return Response(204);
  }));

  // --- tokens, webhooks and the calendar link, managed from a signed-in device ---------------------

  router.get('/v1/api-tokens', authed((r, device) async => _json(200, {'tokens': store.listApiTokens(device.userId)})));

  router.post('/v1/api-tokens', authed((r, device) async {
    final body = await readJson(r);
    if (body is! Map || body['name'] is! String) throw _HttpError(400, 'bad_request', 'Send {"name": "...", "readOnly": false}');
    try {
      final t = store.createApiToken(device.userId, body['name'] as String, readOnly: body['readOnly'] == true);
      return _json(201, {'id': t.id, 'token': t.token, 'note': 'This is the only time the token is shown.'});
    } on ArgumentError catch (e) {
      throw _HttpError(400, 'bad_request', '${e.message}');
    }
  }));

  router.delete('/v1/api-tokens/<id>', authed((r, device) async {
    if (!store.revokeApiToken(device.userId, r.params['id'] ?? '')) throw _HttpError(404, 'not_found', 'No such token');
    return Response(204);
  }));

  router.get('/v1/webhooks', authed((r, device) async => _json(200, {'webhooks': store.listWebhooks(device.userId)})));

  router.post('/v1/webhooks', authed((r, device) async {
    final body = await readJson(r);
    if (body is! Map || body['url'] is! String) throw _HttpError(400, 'bad_request', 'Send {"url": "https://...", "events": ["task.completed"]}');
    final why = await checkWebhookUrl(body['url'] as String, allowPrivate: config.allowPrivateWebhooks);
    if (why != null) throw _HttpError(400, 'bad_url', why);
    final events = body['events'];
    final list = events is List ? events.whereType<String>().toList() : <String>['*'];
    const known = {'*', 'task.added', 'task.updated', 'task.completed', 'task.uncompleted', 'task.deleted', 'project.added', 'project.updated', 'project.deleted', 'comment.added'};
    if (list.isEmpty || list.any((e) => !known.contains(e))) throw _HttpError(400, 'bad_events', 'Events are: ${known.where((e) => e != '*').join(', ')} (or "*" for all)');
    try {
      final w = store.createWebhook(device.userId, body['url'] as String, events: list.join(','));
      return _json(201, {'id': w.id, 'secret': w.secret, 'note': 'This is the only time the secret is shown. Calls are signed with it (see the docs).'});
    } on ArgumentError catch (e) {
      throw _HttpError(400, 'bad_request', '${e.message}');
    }
  }));

  router.delete('/v1/webhooks/<id>', authed((r, device) async {
    if (!store.deleteWebhook(device.userId, r.params['id'] ?? '')) throw _HttpError(404, 'not_found', 'No such webhook');
    return Response(204);
  }));

  router.post('/v1/webhooks/<id>/reactivate', authed((r, device) async {
    if (!store.reactivateWebhook(device.userId, r.params['id'] ?? '')) throw _HttpError(404, 'not_found', 'No such webhook');
    return Response(204);
  }));

  router.get('/v1/inbound-hooks', authed((r, device) async => _json(200, {'hooks': store.listInboundHooks(device.userId)})));

  router.post('/v1/inbound-hooks', authed((r, device) async {
    final body = await readJson(r);
    if (body is! Map || body['name'] is! String) throw _HttpError(400, 'bad_request', 'Send {"name": "...", "projectId": "inbox"}');
    try {
      final h = store.createInboundHook(device.userId, body['name'] as String, projectId: (body['projectId'] as String?) ?? 'inbox');
      return _json(201, {'id': h.id, 'secret': h.secret, 'path': '/hooks/in/${h.id}', 'note': 'This is the only time the secret is shown.'});
    } on ArgumentError catch (e) {
      throw _HttpError(400, 'bad_request', '${e.message}');
    }
  }));

  router.delete('/v1/inbound-hooks/<id>', authed((r, device) async {
    if (!store.deleteInboundHook(device.userId, r.params['id'] ?? '')) throw _HttpError(404, 'not_found', 'No such hook');
    return Response(204);
  }));

  router.get('/v1/calendar', authed((r, device) async => _json(200, {'enabled': store.hasCalendarFeed(device.userId)})));

  router.post('/v1/calendar', authed((r, device) async {
    // Making a new link replaces the old one, so a link that leaked can be cut off.
    final token = store.createCalendarToken(device.userId);
    return _json(201, {'path': '/ical/$token.ics', 'note': 'Add this address to your calendar app. Anyone who has it can read your dated tasks.'});
  }));

  router.delete('/v1/calendar', authed((r, device) async {
    store.deleteCalendarFeed(device.userId);
    return Response(204);
  }));

  // --- Google Calendar -------------------------------------------------------------------------------

  GoogleApi needGoogle() => google ?? (throw _HttpError(501, 'not_configured', 'Google Calendar is not set up on this server. See the server README.'));

  router.get('/v1/google', authed((r, device) async {
    final a = store.googleAccount(device.userId);
    return _json(200, {
      'configured': google != null,
      'connected': a != null,
      if (a != null) ...{
        'calendarReady': a.calendarId != null,
        'timeZone': a.timeZone,
        'lastSync': a.lastSync,
        'lastError': a.lastError,
        'needsReconnect': a.needsReconnect,
      },
    });
  }));

  router.post('/v1/google/connect', authed((r, device) async {
    final g = needGoogle();
    final body = await readJson(r);
    final tz = body is Map && body['timeZone'] is String ? body['timeZone'] as String : 'UTC';
    if (!RegExp(r'^[A-Za-z0-9_+\-/]{1,64}$').hasMatch(tz)) throw _HttpError(400, 'bad_time_zone', 'Send a time zone name such as Asia/Riyadh');
    final state = store.createGoogleState(device.userId, tz);
    return _json(200, {'url': g.authUrl(state).toString()});
  }));

  // Google sends the person's browser back here. There is no sign-in on this route: the one-time
  // state value made for the signed-in device is what says who this is.
  router.get('/google/callback', (Request r) async {
    Response html(int status, String title, String text) => Response(status,
        body: '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>$title</title><h1>$title</h1><p>$text</p>',
        headers: {'content-type': 'text/html; charset=utf-8'});
    final g = needGoogle();
    final q = r.url.queryParameters;
    if (q['error'] != null) return html(400, 'Not connected', 'Google Calendar was not connected (${_safe(q['error']!)}). Go back to TaskFlow and try again.');
    final state = store.consumeGoogleState(q['state'] ?? '');
    final code = q['code'];
    if (state == null || code == null || code.length > 2000) return html(400, 'This link has expired', 'Go back to TaskFlow and choose Connect Google Calendar again.');
    try {
      final tokens = await g.exchangeCode(code);
      final refresh = tokens.refreshToken;
      if (refresh == null) {
        return html(400, 'Google did not give long-term access', 'Open myaccount.google.com/permissions, remove TaskFlow, then connect again.');
      }
      store.saveGoogleAccount(state.userId, refresh, state.timeZone);
    } on GoogleApiError catch (e) {
      return html(502, 'Could not connect', 'Google refused the request: ${_safe(e.message)}');
    } on GoogleAuthError catch (e) {
      return html(400, 'Could not connect', 'Google refused the request: ${_safe(e.message)}');
    }
    final syncer = googleSync;
    syncer?.syncInBackground(state.userId);
    return html(200, 'Google Calendar is connected', 'Your tasks with dates are being added to a calendar called TaskFlow. You can close this tab and go back to the app.');
  });

  router.post('/v1/google/sync', authed((r, device) async {
    final syncer = googleSync ?? (throw _HttpError(501, 'not_configured', 'Google Calendar is not set up on this server'));
    if (store.googleAccount(device.userId) == null) throw _HttpError(409, 'not_connected', 'Google Calendar is not connected');
    if (!limits.allow('gsync:${device.userId}', limit: 10, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '30'});
    }
    final report = await syncer.syncUser(device.userId);
    return _json(200, {'created': report.created, 'updated': report.updated, 'deleted': report.deleted, 'moved': report.pulled, 'error': report.error, 'needsReconnect': report.needsReconnect});
  }));

  router.post('/v1/google/time-zone', authed((r, device) async {
    final body = await readJson(r);
    final tz = body is Map ? body['timeZone'] : null;
    if (tz is! String || !RegExp(r'^[A-Za-z0-9_+\-/]{1,64}$').hasMatch(tz)) throw _HttpError(400, 'bad_time_zone', 'Send {"timeZone": "Asia/Riyadh"}');
    if (store.googleAccount(device.userId) == null) throw _HttpError(409, 'not_connected', 'Google Calendar is not connected');
    store.setGoogleTimeZone(device.userId, tz);
    return Response(204);
  }));

  router.post('/v1/google/disconnect', authed((r, device) async {
    final account = store.googleAccount(device.userId);
    if (account == null) return Response(204);
    final body = await readJson(r);
    final removeCalendar = body is Map && body['deleteCalendar'] == true;
    final g = google;
    if (g != null) {
      try {
        if (removeCalendar && account.calendarId != null) {
          await g.deleteCalendar(await g.accessToken(account.refreshToken), account.calendarId!);
        }
      } catch (_) {
        // If Google cannot be reached the calendar stays; the connection is removed all the same.
      }
      await g.revoke(account.refreshToken);
    }
    store.deleteGoogleAccount(device.userId);
    return Response(204);
  }));

  // --- the incoming webhook: another system adds a task (FR-I3) -------------------------------

  final seenSignatures = <String, DateTime>{};

  router.post('/hooks/in/<id>', (Request r) async {
    final ip = clientIp(r);
    if (!limits.allow('hookip:$ip', limit: config.inboundPerMinute, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '30'});
    }
    final hook = store.inboundHook(r.params['id'] ?? '');
    // The same answer for "no such hook" and "wrong signature", so ids cannot be probed.
    if (hook == null) throw _HttpError(401, 'bad_signature', 'The signature does not match');
    final declared = r.contentLength;
    if (declared != null && declared > 16 * 1024) throw _HttpError(413, 'too_large', 'The request is too large');
    final bytes = <int>[];
    await for (final part in r.read()) {
      bytes.addAll(part);
      if (bytes.length > 16 * 1024) throw _HttpError(413, 'too_large', 'The request is too large');
    }
    final raw = utf8.decode(bytes, allowMalformed: true);
    final why = verifySignedCall(secret: hook.secret, timestamp: r.headers['x-taskflow-timestamp'], signature: r.headers['x-taskflow-signature'], body: raw, now: now());
    if (why != null) throw _HttpError(401, 'bad_signature', why);
    // A signed call can be used once: replaying a captured one adds nothing.
    seenSignatures.removeWhere((_, at) => now().difference(at) > maxTimestampSkew * 2);
    final sig = r.headers['x-taskflow-signature']!.toLowerCase();
    if (seenSignatures.containsKey(sig)) throw _HttpError(409, 'replayed', 'This call was already received');
    seenSignatures[sig] = now();

    var text = raw;
    var offset = int.tryParse(r.headers['x-taskflow-utc-offset-minutes'] ?? '') ?? 0;
    if (r.mimeType == 'application/json') {
      try {
        final j = jsonDecode(raw);
        if (j is! Map || j['text'] is! String) throw const FormatException();
        text = j['text'] as String;
        if (j['utc_offset_minutes'] is int) offset = j['utc_offset_minutes'] as int;
      } on FormatException {
        throw _HttpError(400, 'bad_request', 'Send {"text": "Buy milk tomorrow p1"} or plain text');
      }
    }
    if (offset < -14 * 60 || offset > 14 * 60) offset = 0;
    final local = now().toUtc().add(Duration(minutes: offset));
    try {
      final task = UserModel(store, hook.userId, source: 'hook:${r.params['id']}')
          .taskFromText(text, projectId: hook.projectId, today: DateTime(local.year, local.month, local.day, local.hour, local.minute));
      return _json(201, task);
    } on ModelError catch (e) {
      throw _HttpError(e.status, 'bad_request', e.message);
    }
  });

  // --- the calendar feed: read-only, by secret address ------------------------------------------

  router.get('/ical/<file>', (Request r) {
    final ip = clientIp(r);
    if (!limits.allow('feed:$ip', limit: config.feedPerMinute, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '60'});
    }
    final file = r.params['file'] ?? '';
    final user = file.endsWith('.ics') ? store.userForCalendarToken(file.substring(0, file.length - 4)) : null;
    if (user == null) throw _HttpError(404, 'not_found', 'No such calendar');
    return Response.ok(buildCalendar(UserModel(store, user)), headers: {'content-type': 'text/calendar; charset=utf-8', 'cache-control': 'private, max-age=300'});
  });

  // --- the REST API for scripts (FR-I4) ----------------------------------------------------------------

  registerRest(
    router,
    RestContext(
      store: store,
      readJson: readJson,
      json: _json,
      error: (status, code, message) => _error(_HttpError(status, code, message)),
      authenticate: (Request r) => apiAuth(r),
      fileSize: (userId, hash) => blobs?.size(userId, hash),
    ),
  );

  // --- the remote MCP server, for assistants in the cloud (Claude, ChatGPT, Gemini) ------------------------

  registerMcp(router, McpContext(store: store, authenticate: apiAuth));

  router.delete('/v1/devices/<id>', authed((r, device) async {
    final id = r.params['id'] ?? '';
    // Only the signed-in person's own devices can be revoked (SEC-4, SEC-5).
    if (!store.revokeDevice(device.userId, id)) throw _HttpError(404, 'not_found', 'No such device');
    return Response(204);
  }));

  router.get('/v1/export', authed((r, device) async {
    final all = store.exportAll(device.userId);
    return _json(200, {'fields': [for (final c in all) c.toJson()]});
  }));

  router.post('/v1/me/delete', authed((r, device) async {
    final body = await readJson(r);
    if (body is! Map || body['confirm'] != confirmPhrase) {
      throw _HttpError(400, 'confirm_required', 'Send {"confirm": "$confirmPhrase"}');
    }
    store.deleteUser(device.userId);
    blobs?.deleteUser(device.userId);
    return Response(204);
  }));

  // --- the users-admin page at /admin: email and password --------------------------------------
  //
  // A way in that needs no code and no server access. It has its own cookie, sent only to /admin, and gives only the
  // admin routes below; devices, codes and tokens are untouched by it. The password is set on the command line.

  const adminCookie = 'todoz_admin';

  String sessionCookie(String value, Duration maxAge) =>
      '$adminCookie=$value; Path=/admin; Max-Age=${maxAge.inSeconds}; HttpOnly; Secure; SameSite=Strict';

  String cookieValue(Request r) {
    for (final part in (r.headers['cookie'] ?? '').split(';')) {
      final eq = part.indexOf('=');
      if (eq > 0 && part.substring(0, eq).trim() == adminCookie) return part.substring(eq + 1).trim();
    }
    return '';
  }

  // Another site (or a neighbouring subdomain, which the cookie's SameSite rule lets through) cannot set a header of
  // its own on a request to this one, so asking for one shuts out forged requests.
  void needAdminPage(Request r) {
    if (r.headers['x-todoz-admin'] != '1') throw _HttpError(403, 'forbidden', 'Use the admin page');
  }

  ({String userId, String name, String email}) sessionAuth(Request r) {
    needAdminPage(r);
    final session = store.adminSession(cookieValue(r));
    if (session == null) throw _HttpError(401, 'unauthorized', 'Sign in again');
    if (!limits.allow('adminses:${session.userId}', limit: config.apiPerMinute, window: const Duration(minutes: 1))) {
      throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '30'});
    }
    final who = r.context['who'];
    if (who is Map) who['device'] = DeviceInfo(id: 'adminweb', userId: session.userId, name: 'admin', createdAt: 0);
    return session;
  }

  if (config.webClient) {
    router.get('/admin', (Request r) => webAdminResponse());
    router.get('/admin/', (Request r) => webAdminResponse());

    var checking = 0; // password checks under way: each takes memory, so only a few at once
    // Checked when the email is unknown, so that answer takes as long as a wrong password. No password matches it.
    final nobody = unmatchableHash(config.passwordCost);

    router.post('/admin/api/login', (Request r) async {
      final ip = clientIp(r);
      if (!limits.allow('adminip:$ip', limit: config.adminLoginPerMinute, window: const Duration(minutes: 1))) {
        throw _HttpError(429, 'locked', 'Too many attempts. Wait a minute and try again.', headers: {'retry-after': '60'});
      }
      needAdminPage(r);
      final body = await readJson(r);
      if (body is! Map || body['email'] is! String || body['password'] is! String) {
        throw _HttpError(400, 'bad_request', 'Send {"email": "...", "password": "..."}');
      }
      final email = (body['email'] as String).trim().toLowerCase();
      final password = body['password'] as String;
      _HttpError wrong() => _HttpError(401, 'bad_login', 'Wrong email or password');
      if (email.length > 254 || password.length > maxPasswordLength) throw wrong();
      final keys = ['adminip:$ip', 'adminmail:$email'];
      if (keys.any(locks.isLocked)) {
        throw _HttpError(429, 'locked', 'Too many attempts. Wait 15 minutes and try again.', headers: {'retry-after': '900'});
      }
      if (checking >= 4) throw _HttpError(429, 'slow_down', 'Busy. Try again in a moment.', headers: {'retry-after': '5'});
      // Counted as a failure before the slow check, so tries sent all at once cannot slip past the lock.
      keys.forEach(locks.recordFailure);
      checking++;
      try {
        final login = store.adminLogin(email);
        final stored = login?.passwordHash ?? nobody;
        final right = await verifyPassword(password, stored);
        final token = login != null && right ? store.createAdminSession(login.userId, stored) : null;
        if (login == null || token == null) throw wrong();
        keys.forEach(locks.reset);
        final who = r.context['who'];
        if (who is Map) who['device'] = DeviceInfo(id: 'adminweb', userId: login.userId, name: 'admin', createdAt: 0);
        return _json(200, {'name': login.name, 'email': login.email}, headers: {'set-cookie': sessionCookie(token, adminSessionMax)});
      } finally {
        checking--;
      }
    });

    router.get('/admin/api/session', (Request r) async {
      final session = sessionAuth(r);
      return _json(200, {'name': session.name, 'email': session.email});
    });

    router.post('/admin/api/logout', (Request r) async {
      needAdminPage(r);
      store.endAdminSession(cookieValue(r));
      return Response(204, headers: {'set-cookie': sessionCookie('', Duration.zero)});
    });
  }

  // --- running the server: the People page, and the same under /admin ------------------------
  //
  // Only an admin (made on the server's command line, `user admin <name>`) may use these: under /v1/admin when signed
  // in through the web page with a code, under /admin/api when signed in there with a password. A token made for
  // scripts or assistants never can, even when it belongs to an admin.

  RestAuth adminAuth(Request r) {
    if (r.url.path.startsWith('admin/api/')) return RestAuth(sessionAuth(r).userId, 'admin-session', false);
    final RestAuth auth;
    try {
      auth = apiAuth(r);
    } on RestRefusal catch (e) {
      throw _HttpError(e.status, e.code, e.message, headers: e.headers);
    }
    if (!store.isAdmin(auth.userId) || !store.isBrowserToken(auth.tokenId)) {
      throw _HttpError(403, 'not_admin', 'Only an admin who signed in through the web page can do this');
    }
    if (auth.readOnly) throw _HttpError(403, 'read_only', 'This sign-in can only read');
    return auth;
  }

  Map<String, Object?> personView(Map<String, Object?> p) {
    final id = p['id'] as String;
    final model = UserModel(store, id, source: 'admin');
    final open = model.tasks().length;
    final all = model.tasks(includeCompleted: true).length;
    return {...p, 'openTasks': open, 'completedTasks': all - open, 'storageBytes': blobs?.usedBytes(id) ?? 0};
  }

  Map<String, Object?> findPerson(String id) {
    for (final p in store.listPeople()) {
      if (p['id'] == id) return p;
    }
    throw _HttpError(404, 'not_found', 'No such person');
  }

  /// Lets the web page ask whether to show the People page. True only for an admin signed in through the web page.
  router.get('/v1/admin/status', (Request r) async {
    final RestAuth auth;
    try {
      auth = apiAuth(r);
    } on RestRefusal catch (e) {
      throw _HttpError(e.status, e.code, e.message, headers: e.headers);
    }
    return _json(200, {'admin': store.isAdmin(auth.userId) && store.isBrowserToken(auth.tokenId)});
  });

  for (final base in ['/v1/admin', if (config.webClient) '/admin/api']) {
    router.get('$base/people', (Request r) async {
      final admin = adminAuth(r);
      final people = [for (final p in store.listPeople()) personView(p)];
      int sum(String key) => people.fold<int>(0, (a, p) => a + (p[key] as int));
      return _json(200, {
        'you': admin.userId,
        'people': people,
        'server': {
          'people': people.length,
          'openTasks': sum('openTasks'),
          'completedTasks': sum('completedTasks'),
          'storageBytes': sum('storageBytes'),
          'databaseBytes': store.databaseBytes(),
          'activeDevices': people.fold<int>(0, (a, p) => a + (p['devices'] as List).where((d) => (d as Map)['revoked'] != true).length),
        },
      });
    });

    router.post('$base/people', (Request r) async {
      adminAuth(r);
      final body = await readJson(r);
      if (body is! Map || body['name'] is! String) throw _HttpError(400, 'bad_request', 'Send {"name": "..."}');
      try {
        final a = store.createUser(body['name'] as String);
        return _json(201, {'person': personView(findPerson(a.id))});
      } on ArgumentError catch (e) {
        throw _HttpError(409, 'cannot_create', '${e.message}');
      }
    });

    router.post('$base/people/<id>', (Request r, String id) async {
      adminAuth(r);
      findPerson(id);
      final body = await readJson(r);
      if (body is! Map || body['name'] is! String) throw _HttpError(400, 'bad_request', 'Send {"name": "..."}');
      if (!store.renameUser(id, body['name'] as String)) {
        throw _HttpError(409, 'cannot_rename', 'A name is 1 to 40 letters, digits, spaces, dots, dashes or underscores, and nobody else may have it');
      }
      return _json(200, {'person': personView(findPerson(id))});
    });

    /// A one-time sign-in code for a person: for a new person, or one who lost their devices ("forgot password": ToDoz has none).
    router.post('$base/people/<id>/invite', (Request r, String id) async {
      adminAuth(r);
      findPerson(id);
      final body = (r.contentLength ?? 0) > 0 ? await readJson(r) : const {};
      final minutes = body is Map && body['minutes'] is int ? body['minutes'] as int : pairingCodeTtl.inMinutes;
      if (!const {10, 60, 1440, 10080}.contains(minutes)) {
        throw _HttpError(400, 'bad_request', 'A code lasts 10 minutes, 1 hour, 1 day or 7 days');
      }
      final code = store.createInvite(id, ttl: Duration(minutes: minutes));
      return _json(200, {
        'code': formatPairingCode(code),
        'minutes': minutes,
        'expiresAt': now().add(Duration(minutes: minutes)).millisecondsSinceEpoch ~/ 1000,
      });
    });

    /// "Lost access": signs the person out everywhere. Pair it with a new code.
    router.post('$base/people/<id>/sign-out-all', (Request r, String id) async {
      final admin = adminAuth(r);
      findPerson(id);
      if (id == admin.userId) throw _HttpError(409, 'cannot_sign_yourself_out', 'Sign yourself out with the Sign out button, or remove one device at a time');
      final done = store.signOutEverywhere(id);
      return _json(200, {'devices': done.devices, 'tokens': done.tokens});
    });

    router.delete('$base/people/<id>/devices/<deviceId>', (Request r, String id, String deviceId) async {
      adminAuth(r);
      findPerson(id);
      if (!store.revokeDevice(id, deviceId)) throw _HttpError(404, 'not_found', 'No such device');
      return Response(204);
    });

    router.delete('$base/people/<id>/browsers/<tokenId>', (Request r, String id, String tokenId) async {
      adminAuth(r);
      findPerson(id);
      // Only a browser sign-in: this page does not reach a person's tokens for scripts and assistants.
      if (!store.isBrowserToken(tokenId) || !store.revokeApiToken(id, tokenId)) throw _HttpError(404, 'not_found', 'No such browser');
      return Response(204);
    });

    router.post('$base/people/<id>/delete', (Request r, String id) async {
      final admin = adminAuth(r);
      final person = findPerson(id);
      final body = await readJson(r);
      if (body is! Map || body['confirm'] != person['name']) {
        throw _HttpError(400, 'confirm_required', 'Send {"confirm": "<the person\'s name>"}');
      }
      if (id == admin.userId) throw _HttpError(409, 'cannot_delete_yourself', 'You cannot delete yourself here');
      if (person['isAdmin'] == true) throw _HttpError(409, 'cannot_delete_admin', 'Take away admin first, on the server: user admin <name> --remove');
      store.deleteUser(id);
      blobs?.deleteUser(id);
      return Response(204);
    });

    /// A consistent copy of the whole database, for the owner to keep. It has everyone's tasks but not attachment files.
    router.get('$base/backup', (Request r) async {
      final admin = adminAuth(r);
      if (!limits.allow('adminbackup:${admin.userId}', limit: 5, window: const Duration(minutes: 1))) {
        throw _HttpError(429, 'slow_down', 'Too many requests', headers: {'retry-after': '60'});
      }
      final dir = Directory.systemTemp.createTempSync('todoz-backup-');
      final file = File('${dir.path}${Platform.pathSeparator}backup.sqlite');
      try {
        store.backupTo(file.path);
      } catch (_) {
        dir.deleteSync(recursive: true);
        rethrow;
      }
      Stream<List<int>> body() async* {
        try {
          yield* file.openRead();
        } finally {
          try {
            dir.deleteSync(recursive: true);
          } catch (_) {}
        }
      }

      final day = now().toUtc().toIso8601String().substring(0, 10);
      return Response(200, body: body(), headers: {
        'content-type': 'application/octet-stream',
        'content-length': '${file.lengthSync()}',
        'content-disposition': 'attachment; filename="todoz-backup-$day.sqlite"',
      });
    });
  }

  router.all('/<ignored|.*>', (Request r) => _json(404, {'error': 'not_found', 'message': 'No such route'}));

  // --- middleware ---------------------------------------------------------------------

  // The address of /mcp/<token> holds a secret, so logs show /mcp/... instead.
  String logPath(Request request) => request.url.path.startsWith('mcp/') ? 'mcp/...' : request.url.path;

  Middleware errors() => (inner) => (request) async {
        try {
          return await inner(request);
        } on _HttpError catch (e) {
          return _error(e);
        } catch (e, st) {
          // The caller learns nothing; the owner's log gets the reason (no request data).
          final where = st.toString().split('\n').take(6).join(' | ');
          log?.call('${now().toUtc().toIso8601String()} internal error on ${request.method} /${logPath(request)}: ${e.runtimeType}: $e [$where]');
          return _json(500, {'error': 'server_error', 'message': 'Something went wrong on the server'});
        }
      };

  Middleware headers() => (inner) => (request) async {
        final response = await inner(request);
        return response.change(headers: {
          'strict-transport-security': 'max-age=31536000',
          'x-content-type-options': 'nosniff',
          // The web page brings its own policy and caching (its files are named by content); everything else gets the strictest.
          if (!response.headers.containsKey('cache-control')) 'cache-control': 'no-store',
          if (!response.headers.containsKey('content-security-policy')) 'content-security-policy': "default-src 'none'",
          'referrer-policy': 'no-referrer',
        });
      };

  // The access log records who, what and when, never bodies, headers or tokens (SEC-12).
  Middleware access() => (inner) => (request) async {
        final started = now();
        final holder = <String, Object?>{};
        final response = await inner(request.change(context: {'who': holder}));
        final ctx = holder['device'];
        final who = ctx is DeviceInfo ? 'user=${ctx.userId.substring(0, 8)} device=${ctx.id.substring(0, 8)}' : 'user=- device=-';
        final ms = now().difference(started).inMilliseconds;
        log?.call('${now().toUtc().toIso8601String()} $who ${request.method} /${logPath(request)} ${response.statusCode} ${ms}ms ip=${clientIp(request)}');
        return response;
      };

  return const Pipeline().addMiddleware(access()).addMiddleware(headers()).addMiddleware(errors()).addHandler(router.call);
}
