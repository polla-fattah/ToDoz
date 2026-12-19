// Connecting an AI assistant (Claude, Gemini, ChatGPT) to the user's ToDoz server, in plain words. Behind the
// screens it is an access key and a private address; the person only ever meets "the link".

/// The three server calls this needs (the sync server's `ServerApi` has them).
abstract class AiTokenApi {
  Future<List<Map<String, Object?>>> listApiTokens();
  Future<String> createApiToken(String name, {required bool readOnly});
  Future<void> revokeApiToken(String id);
}

enum Assistant {
  claude(
    'Claude',
    'https://claude.ai',
    [
      'Open Claude on the web or in its app.',
      'Go to Settings, then Connectors, then "Add custom connector".',
      'Name it ToDoz. In the address box, paste the link. Leave the other boxes empty.',
      'Start a new chat and turn ToDoz on.',
    ],
    'Custom connectors may need a paid Claude plan.',
  ),
  gemini(
    'Gemini',
    'https://gemini.google.com',
    [
      'Open Gemini.',
      'Look in its settings for "Connected apps", then "Other", then "Add a custom app".',
      'Name it ToDoz and paste the link as its address.',
      'Start a new chat and turn ToDoz on.',
    ],
    'Google gives this only to some plans. If you do not see it, use the command for a computer below.',
  ),
  chatgpt(
    'ChatGPT',
    'https://chatgpt.com',
    [
      'Open ChatGPT.',
      'Go to Settings, then Apps, then Advanced, and turn on "Developer mode".',
      'Create a new app. For the address, paste the link. For authentication, choose "No authentication".',
      'In a chat, pick ToDoz from the tools menu.',
    ],
    'Developer mode is a beta and only some plans have it.',
  );

  const Assistant(this.label, this.site, this.steps, this.note);

  final String label;

  /// Where to open the assistant.
  final String site;

  /// What to do there, one action each.
  final List<String> steps;

  /// A caution that goes under the steps.
  final String? note;

  /// What the access is called on the server, so it can be found again and cancelled.
  String get accessName => '$label (AI)';
}

String _mcpBase(Uri base) => '${base.scheme}://${base.authority}${base.path.replaceAll(RegExp(r'/+$'), '')}/mcp';

/// The private address an assistant is given. It contains the secret, so it works like a password.
String aiLink(Uri base, String secret) => '${_mcpBase(base)}/$secret';

/// The same address with only the start of the secret, safe to show on screen.
String shownLink(Uri base, String secret) => '${_mcpBase(base)}/${secret.length > 8 ? '${secret.substring(0, 8)}…' : secret}';

/// For the Gemini command-line tool on a computer: one command to paste, the secret already in it.
String geminiCommand(Uri base, String secret) => 'gemini mcp add --transport http --header "Authorization: Bearer $secret" todoz ${_mcpBase(base)}';

class ConnectedAi {
  const ConnectedAi({required this.id, required this.canChange, required this.used});
  final String id;
  final bool canChange;
  final bool used;
}

class AiConnector {
  AiConnector(this.api, this.base);

  final AiTokenApi api;

  /// The sync server's address.
  final Uri base;

  Future<List<Map<String, Object?>>> _mine(Assistant a) async => [
        for (final t in await api.listApiTokens())
          if (t['name'] == a.accessName) t,
      ];

  /// Which assistants are connected now.
  Future<Map<Assistant, ConnectedAi>> connected() async {
    final out = <Assistant, ConnectedAi>{};
    for (final a in Assistant.values) {
      final mine = await _mine(a);
      if (mine.isEmpty) continue;
      final t = mine.last;
      out[a] = ConnectedAi(id: t['id']! as String, canChange: t['readOnly'] != true, used: t['lastUsed'] != null);
    }
    return out;
  }

  /// Makes a new access for [a] and returns its secret. An earlier one for the same assistant is cancelled (after the
  /// new one exists, so a failure never leaves the person with nothing); nothing else is touched.
  Future<String> connectSecret(Assistant a, {required bool canChange}) async {
    final old = [for (final t in await _mine(a)) t['id']! as String];
    final secret = await api.createApiToken(a.accessName, readOnly: !canChange);
    for (final id in old) {
      await api.revokeApiToken(id);
    }
    return secret;
  }

  /// Like [connectSecret], returning the whole private link.
  Future<String> connect(Assistant a, {required bool canChange}) async => aiLink(base, await connectSecret(a, canChange: canChange));

  Future<void> disconnect(Assistant a) async {
    for (final t in await _mine(a)) {
      await api.revokeApiToken(t['id']! as String);
    }
  }
}
