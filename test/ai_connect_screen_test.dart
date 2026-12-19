import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow/sync/ai_connect.dart';
import 'package:taskflow/ui/ai_connect_screen.dart';

import 'support/fake_ai_api.dart';

void main() {
  final base = Uri.parse('https://todoz.polla.dev');
  late FakeAiApi api;
  late AiConnector connector;
  late List<String> clipboard;

  setUp(() {
    api = FakeAiApi();
    connector = AiConnector(api, base);
    clipboard = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard.add((call.arguments as Map)['text'] as String);
      return null;
    });
  });

  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

  Future<void> open(WidgetTester tester, Assistant a) async {
    await tester.pumpWidget(const SizedBox()); // a fresh screen each time, as when the person opens one from Settings
    await tester.pumpWidget(MaterialApp(home: AiConnectScreen(assistant: a, connector: connector)));
    await tester.pumpAndSettle();
  }

  group('the screen for one assistant', () {
    testWidgets('first it only asks; nothing is made until the button is pressed', (tester) async {
      await open(tester, Assistant.claude);
      expect(find.text('Connect Claude'), findsWidgets);
      expect(find.textContaining('change your tasks'), findsWidgets);
      expect(find.byKey(const Key('ai-copy-link')), findsNothing);
      expect(api.created, isEmpty);
    });

    testWidgets('pressing connect makes the access and shows the start of the link, never all of it', (tester) async {
      await open(tester, Assistant.claude);
      await tester.tap(find.byKey(const Key('ai-connect-button')));
      await tester.pumpAndSettle();
      expect(api.created.single, (name: 'Claude (AI)', readOnly: false));
      expect(find.textContaining('https://todoz.polla.dev/mcp/tf_secre…'), findsOneWidget);
      expect(find.textContaining('xxxxxxxx'), findsNothing); // the rest of the secret is not on screen
      expect(find.textContaining('paste the link'), findsWidgets);
      expect(find.byKey(const Key('ai-copy-link')), findsOneWidget);
    });

    testWidgets('Copy link puts the whole private link on the clipboard', (tester) async {
      await open(tester, Assistant.claude);
      await tester.tap(find.byKey(const Key('ai-connect-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ai-copy-link')));
      await tester.pumpAndSettle();
      expect(clipboard.single, startsWith('https://todoz.polla.dev/mcp/tf_secret'));
      expect(clipboard.single.length, greaterThan(40));
    });

    testWidgets('choosing "only look" makes a read-only access', (tester) async {
      await open(tester, Assistant.claude);
      await tester.tap(find.byKey(const Key('ai-can-change')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('ai-connect-button')));
      await tester.pumpAndSettle();
      expect(api.created.single.readOnly, isTrue);
    });

    testWidgets('only Gemini offers the command for a computer, with the secret inside', (tester) async {
      await open(tester, Assistant.gemini);
      await tester.tap(find.byKey(const Key('ai-connect-button')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.byKey(const Key('ai-copy-command')), 200);
      await tester.tap(find.byKey(const Key('ai-copy-command')));
      await tester.pumpAndSettle();
      expect(clipboard.single, startsWith('gemini mcp add --transport http --header "Authorization: Bearer tf_secret'));
      await open(tester, Assistant.chatgpt);
      await tester.tap(find.byKey(const Key('ai-connect-button')));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai-copy-command')), findsNothing);
      expect(find.text('Try it'), findsOneWidget); // scrolled to the bottom, and no command button there
    });

    testWidgets('an assistant that is already connected can be disconnected, or given a new link', (tester) async {
      await connector.connect(Assistant.claude, canChange: true);
      await open(tester, Assistant.claude);
      expect(find.textContaining('is connected'), findsOneWidget);
      expect(find.byKey(const Key('ai-copy-link')), findsNothing); // the old link cannot be shown again
      await tester.tap(find.byKey(const Key('ai-disconnect-button')));
      await tester.pumpAndSettle();
      expect((await connector.connected()), isEmpty);
    });

    testWidgets('a failure is said in words and the person can try again', (tester) async {
      api.failCreate = true;
      await open(tester, Assistant.claude);
      await tester.tap(find.byKey(const Key('ai-connect-button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not connect'), findsOneWidget);
      expect(find.byKey(const Key('ai-connect-button')), findsOneWidget);
    });
  });

  group('the section in Settings', () {
    testWidgets('lists the three assistants and marks the connected one', (tester) async {
      await connector.connect(Assistant.gemini, canChange: true);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ListView(children: [AiAssistantsSection(connector: connector)]))));
      await tester.pumpAndSettle();
      expect(find.text('Connect an AI assistant'), findsOneWidget);
      for (final a in Assistant.values) {
        expect(find.text(a.label), findsWidgets);
      }
      expect(find.textContaining('Connected'), findsOneWidget);
      expect(find.textContaining(RegExp(r'token|MCP', caseSensitive: false)), findsNothing);
    });
  });
}
