import 'package:taskflow/sync/ai_connect.dart';

class FakeAiApi implements AiTokenApi {
  final tokens = <Map<String, Object?>>[
    {'id': 'web', 'name': 'Web browser 2026-10-20', 'readOnly': false, 'lastUsed': 1},
  ];
  final created = <({String name, bool readOnly})>[];
  final revoked = <String>[];
  var next = 0;
  var failCreate = false;

  @override
  Future<List<Map<String, Object?>>> listApiTokens() async => [for (final t in tokens) {...t}];

  @override
  Future<String> createApiToken(String name, {required bool readOnly}) async {
    if (failCreate) throw StateError('server unreachable');
    created.add((name: name, readOnly: readOnly));
    final id = 'id${next++}';
    tokens.add({'id': id, 'name': name, 'readOnly': readOnly, 'lastUsed': null});
    return 'tf_secret${'x' * 24}$id';
  }

  @override
  Future<void> revokeApiToken(String id) async {
    revoked.add(id);
    tokens.removeWhere((t) => t['id'] == id);
  }
}
