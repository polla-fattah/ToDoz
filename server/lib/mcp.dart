/// A remote MCP server (Model Context Protocol over Streamable HTTP) at `/mcp`, so assistants that run in the
/// cloud (Claude, ChatGPT, Gemini) can read and manage the owner's tasks, projects, sections and labels (see mcp_tools.dart for the tools). It uses the same personal API
/// tokens as the REST API: `Authorization: Bearer tf_...` or, for apps that cannot send a header, the token in
/// the address (`/mcp/tf_...`). A read-only token can look but not change anything.
library;

import 'dart:async';
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'mcp_tools.dart';
import 'model.dart';
import 'rest.dart' show RestAuth, RestRefusal;
import 'store.dart';

/// What the MCP routes need from the surrounding server.
class McpContext {
  McpContext({required this.store, required this.authenticate, this.maxBodyBytes = 256 * 1024});

  final Store store;

  /// Checks the API token (from the header, or [urlToken] from the address) and the rate limit; throws [RestRefusal].
  final RestAuth Function(Request, String? urlToken) authenticate;
  final int maxBodyBytes;
}

const supportedProtocols = ['2025-06-18', '2025-03-26', '2024-11-05'];

const _instructions = 'ToDoz is the owner\'s task manager. Start with get_workspace_overview to see every project, section and '
    'label (and what is overdue or due today) in one call. Use add_task with a Quick Add line (dates like "tomorrow 5pm" or '
    '"every monday", p1 to p4 for priority, #Project, %label). To find tasks use list_tasks (it searches and filters, can '
    'show completed ones, and takes lists of task ids, projects and labels); get_task gives everything about one task; '
    'update_task changes any field, and projects, sections and labels can be given by name. When you have two or more '
    'things to do, use the bulk_ tools (bulk_create_tasks, bulk_update_tasks, bulk_complete_tasks, bulk_delete_tasks, '
    'bulk_create_projects, bulk_create_labels) instead of repeating a single-item tool: they take up to 50 items, and '
    'answer with what worked and what failed. Deleting moves things to the trash (the apps keep them for 30 days), so '
    'ask the owner before deleting anything, and before changing many tasks at once. '
    'The server does not know the owner\'s time zone: when you know their current local date and time, pass it as '
    'local_now (like 2026-10-23T14:30) so "today" and "tomorrow" mean theirs.';

Map<String, Object?> _error(Object? id, int code, String message) => {'jsonrpc': '2.0', 'id': id, 'error': {'code': code, 'message': message}};

/// Answers one JSON-RPC message; null for a notification or a response (nothing is sent back).
Map<String, Object?>? _handle(Object? message, McpContext c, RestAuth auth) {
  if (message is! Map) return _error(null, -32600, 'Send a JSON-RPC request object');
  final method = message['method'];
  final hasId = message.containsKey('id');
  final id = message['id'];
  if (method == null && hasId) return null; // a response to something we never asked
  if (method is! String || message['jsonrpc'] != '2.0') return _error(hasId ? id : null, -32600, 'Not a JSON-RPC 2.0 request');
  if (!hasId) return null; // a notification, such as notifications/initialized

  final params = message['params'] is Map ? (message['params'] as Map).cast<String, Object?>() : const <String, Object?>{};
  Map<String, Object?> ok(Object? result) => {'jsonrpc': '2.0', 'id': id, 'result': result};

  switch (method) {
    case 'initialize':
      final asked = params['protocolVersion'];
      return ok({
        'protocolVersion': supportedProtocols.contains(asked) ? asked : supportedProtocols.first,
        'capabilities': {'tools': {'listChanged': false}},
        'serverInfo': {'name': 'todoz', 'title': 'ToDoz', 'version': '1.0.0'},
        'instructions': _instructions,
      });
    case 'ping':
      return ok(const {});
    case 'tools/list':
      return ok({'tools': [for (final t in mcpTools) if (!(t.writes && auth.readOnly)) t.toJson()]});
    case 'tools/call':
      final name = params['name'];
      if (name is! String) return _error(id, -32602, 'Give the tool name');
      final tool = mcpTools.where((t) => t.name == name).firstOrNull;
      if (tool == null) return _error(id, -32602, 'Unknown tool: $name');
      final args = params['arguments'] is Map ? (params['arguments'] as Map).cast<String, Object?>() : const <String, Object?>{};
      String text;
      var failed = false;
      try {
        if (tool.writes && auth.readOnly) {
          throw McpToolFailure('This API token is read-only, so it can look at tasks but not add or change them. Make a token without "read only" in the ToDoz app under Settings > Calendar and integrations > API access.');
        }
        text = jsonEncode(callMcpTool(UserModel(c.store, auth.userId, source: 'mcp:${auth.tokenId}', enforceRoles: true), name, args));
      } on McpToolFailure catch (e) {
        text = e.message;
        failed = true;
      }
      return ok({
        'content': [
          {'type': 'text', 'text': text},
        ],
        if (failed) 'isError': true,
      });
  }
  return _error(id, -32601, 'Method not found: $method');
}

Response _rpc(int status, Object? body, {Map<String, String> headers = const {}}) =>
    Response(status, body: body == null ? null : jsonEncode(body), headers: {if (body != null) 'content-type': 'application/json; charset=utf-8', ...headers});

void registerMcp(Router router, McpContext c) {
  Future<Response> post(Request r, String? urlToken) async {
    final RestAuth auth;
    try {
      auth = c.authenticate(r, urlToken);
    } on RestRefusal catch (e) {
      return _rpc(e.status, _error(null, -32001, e.message), headers: e.headers);
    }
    final declared = r.contentLength;
    if (declared != null && declared > c.maxBodyBytes) return _rpc(413, _error(null, -32600, 'The request is too large'));
    final bytes = <int>[];
    await for (final part in r.read()) {
      bytes.addAll(part);
      if (bytes.length > c.maxBodyBytes) return _rpc(413, _error(null, -32600, 'The request is too large'));
    }
    final Object? message;
    try {
      message = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return _rpc(400, _error(null, -32700, 'The body is not valid JSON'));
    }
    if (message is List) {
      if (message.isEmpty || message.length > 20) return _rpc(400, _error(null, -32600, 'Send between 1 and 20 messages'));
      final replies = [for (final m in message) _handle(m, c, auth)].whereType<Map<String, Object?>>().toList();
      return replies.isEmpty ? Response(202) : _rpc(200, replies);
    }
    final reply = _handle(message, c, auth);
    return reply == null ? Response(202) : _rpc(200, reply);
  }

  // This server never starts a stream of its own, so GET and DELETE are refused, which the protocol allows.
  Response notAllowed() => _rpc(405, _error(null, -32000, 'Use POST'), headers: {'allow': 'POST'});

  router.post('/mcp', (Request r) => post(r, null));
  router.post('/mcp/<token>', (Request r, String token) => post(r, token));
  router.get('/mcp', (Request r) => notAllowed());
  router.get('/mcp/<token>', (Request r, String token) => notAllowed());
  router.delete('/mcp', (Request r) => notAllowed());
  router.delete('/mcp/<token>', (Request r, String token) => notAllowed());
}
