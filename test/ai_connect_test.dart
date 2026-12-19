import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/sync/ai_connect.dart';

import 'support/fake_ai_api.dart';

void main() {
  final base = Uri.parse('https://todoz.polla.dev');

  group('the link and the command', () {
    test('the link is the server address, /mcp/ and the secret', () {
      expect(aiLink(base, 'tf_abc'), 'https://todoz.polla.dev/mcp/tf_abc');
    });

    test('a server kept under a path, or with a trailing slash, still gives a clean link', () {
      expect(aiLink(Uri.parse('https://example.com/todoz/'), 'tf_abc'), 'https://example.com/todoz/mcp/tf_abc');
      expect(aiLink(Uri.parse('http://192.168.1.5:8080'), 'tf_abc'), 'http://192.168.1.5:8080/mcp/tf_abc');
    });

    test('the shown link keeps only the start of the secret', () {
      expect(shownLink(base, 'tf_abcdefghijklmnopqrstuvwxyz'), 'https://todoz.polla.dev/mcp/tf_abcde…');
    });

    test('the Gemini command has the secret in the header and the address without it', () {
      expect(geminiCommand(base, 'tf_abc'),
          'gemini mcp add --transport http --header "Authorization: Bearer tf_abc" todoz https://todoz.polla.dev/mcp');
    });
  });

  group('the assistants', () {
    test('each has a name, a site and numbered steps that say where to paste the link', () {
      for (final a in Assistant.values) {
        expect(a.label, isNotEmpty);
        expect(Uri.parse(a.site).scheme, 'https');
        expect(a.steps.length, greaterThanOrEqualTo(3));
        expect(a.steps.join(' '), contains('paste the link'));
      }
    });

    test('no screen text uses the words token, MCP or API', () {
      for (final a in Assistant.values) {
        expect('${a.label} ${a.steps.join(' ')} ${a.note ?? ''}', isNot(matches(RegExp(r'token|MCP|\bAPI\b', caseSensitive: false))));
      }
    });
  });

  group('connecting', () {
    test('connect makes one access named after the assistant and returns the link', () async {
      final api = FakeAiApi();
      final link = await AiConnector(api, base).connect(Assistant.claude, canChange: true);
      expect(api.created, [(name: 'Claude (AI)', readOnly: false)]);
      expect(link, startsWith('https://todoz.polla.dev/mcp/tf_secret'));
    });

    test('"only look" makes a read-only access', () async {
      final api = FakeAiApi();
      await AiConnector(api, base).connect(Assistant.gemini, canChange: false);
      expect(api.created.single, (name: 'Gemini (AI)', readOnly: true));
    });

    test('connecting again cancels the earlier access of the same assistant and nothing else', () async {
      final api = FakeAiApi();
      final c = AiConnector(api, base);
      await c.connect(Assistant.claude, canChange: true);
      await c.connect(Assistant.gemini, canChange: true);
      await c.connect(Assistant.claude, canChange: true);
      expect(api.revoked, ['id0']);
      expect(api.tokens.where((t) => t['name'] == 'Claude (AI)').length, 1);
      expect(api.tokens.any((t) => t['id'] == 'web'), isTrue);
      expect(api.tokens.any((t) => t['name'] == 'Gemini (AI)'), isTrue);
    });

    test('connected lists only the assistants, with what they may do and whether they were used', () async {
      final api = FakeAiApi();
      final c = AiConnector(api, base);
      expect(await c.connected(), isEmpty);
      await c.connect(Assistant.claude, canChange: false);
      final list = await c.connected();
      expect(list.keys, [Assistant.claude]);
      expect(list[Assistant.claude]!.canChange, isFalse);
      expect(list[Assistant.claude]!.used, isFalse);
    });

    test('disconnect cancels that assistant only', () async {
      final api = FakeAiApi();
      final c = AiConnector(api, base);
      await c.connect(Assistant.claude, canChange: true);
      await c.connect(Assistant.chatgpt, canChange: true);
      await c.disconnect(Assistant.claude);
      expect((await c.connected()).keys, [Assistant.chatgpt]);
      expect(api.tokens.any((t) => t['id'] == 'web'), isTrue);
    });
  });
}
