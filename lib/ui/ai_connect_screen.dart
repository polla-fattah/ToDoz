import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../sync/ai_connect.dart';
import '../sync/sync_engine.dart';
import 'common.dart';

String _why(Object e, String name) {
  final detail = e is SyncTransportException ? ' ${e.message}' : ' Check that sync is working, then try again.';
  return 'Could not connect $name.$detail';
}

/// "Connect an AI assistant" in Settings, Calendar and integrations: one button per assistant, and which are connected.
class AiAssistantsSection extends StatefulWidget {
  const AiAssistantsSection({super.key, required this.connector});

  final AiConnector connector;

  @override
  State<AiAssistantsSection> createState() => _AiAssistantsSectionState();
}

class _AiAssistantsSectionState extends State<AiAssistantsSection> {
  Map<Assistant, ConnectedAi> _connected = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await widget.connector.connected();
      if (mounted) setState(() => _connected = c);
    } catch (_) {
      // The list is only a convenience; the buttons still work.
    }
  }

  Future<void> _open(Assistant a) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AiConnectScreen(assistant: a, connector: widget.connector)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Connect an AI assistant', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 4),
      const Text('Let Claude, Gemini or ChatGPT add your tasks and look at them. Pick one and follow the steps.'),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final a in Assistant.values)
          OutlinedButton.icon(
            key: Key('ai-open-${a.name}'),
            onPressed: () => _open(a),
            icon: Icon(_connected.containsKey(a) ? Icons.check_circle_outline : Icons.smart_toy_outlined),
            label: Text(a.label),
          ),
      ]),
      for (final e in _connected.entries)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.link),
          title: Text(e.key.label),
          subtitle: Text('Connected, ${e.value.canChange ? 'can change your tasks' : 'only looks'}${e.value.used ? '' : ', not used yet'}'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _open(e.key),
        ),
    ]);
  }
}

/// One assistant: choose what it may do, make the link, copy it, and follow the steps.
class AiConnectScreen extends StatefulWidget {
  const AiConnectScreen({super.key, required this.assistant, required this.connector});

  final Assistant assistant;
  final AiConnector connector;

  @override
  State<AiConnectScreen> createState() => _AiConnectScreenState();
}

class _AiConnectScreenState extends State<AiConnectScreen> {
  ConnectedAi? _current;
  bool _canChange = true;
  String? _secret; // only in memory, only until the person leaves this screen
  bool _busy = false;
  String? _error;

  Assistant get a => widget.assistant;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = (await widget.connector.connected())[a];
      if (mounted) setState(() => _current = c);
    } catch (_) {
      // Shown as not connected; pressing the button reports the real problem.
    }
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final secret = await widget.connector.connectSecret(a, canChange: _canChange);
      final c = (await widget.connector.connected())[a];
      if (mounted) {
        setState(() {
          _secret = secret;
          _current = c;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _why(e, a.label));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.connector.disconnect(a);
      if (mounted) {
        setState(() {
          _current = null;
          _secret = null;
        });
        showMessage(context, '${a.label} is disconnected. Its link stops working.');
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not disconnect ${a.label}. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String text, String done) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showMessage(context, done);
  }

  @override
  Widget build(BuildContext context) {
    final secret = _secret;
    final base = widget.connector.base;
    return Scaffold(
      appBar: AppBar(title: Text('Connect ${a.label}')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (secret == null) ..._choose(context) else ..._link(context, base, secret),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      ]),
    );
  }

  List<Widget> _choose(BuildContext context) {
    final current = _current;
    return [
      if (current != null) ...[
        Text('${a.label} is connected. ${current.canChange ? 'It can change your tasks.' : 'It can only look at your tasks.'}', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(current.used ? 'It has been used.' : 'It has not been used yet.'),
        const SizedBox(height: 4),
        const Text('The link cannot be shown again. If you lost it, make a new one: the old one then stops working.'),
        const SizedBox(height: 16),
      ] else ...[
        Text('Let ${a.label} work with your tasks.', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text('ToDoz makes a private link for ${a.label}. You will copy it into ${a.label} in the next step.'),
        const SizedBox(height: 16),
      ],
      SwitchListTile(
        key: const Key('ai-can-change'),
        contentPadding: EdgeInsets.zero,
        title: Text('Let ${a.label} add and change your tasks'),
        subtitle: Text(_canChange ? 'It can add tasks and mark them done.' : 'Off: it can only look at your tasks.'),
        value: _canChange,
        onChanged: _busy ? null : (v) => setState(() => _canChange = v),
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        key: const Key('ai-connect-button'),
        onPressed: _busy ? null : _connect,
        icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.link),
        label: Text(current == null ? 'Connect ${a.label}' : 'Make a new link'),
      ),
      if (current != null) ...[
        const SizedBox(height: 8),
        OutlinedButton.icon(key: const Key('ai-disconnect-button'), onPressed: _busy ? null : _disconnect, icon: const Icon(Icons.link_off), label: Text('Disconnect ${a.label}')),
      ],
    ];
  }

  List<Widget> _link(BuildContext context, Uri base, String secret) {
    final text = Theme.of(context).textTheme;
    return [
      Text('Your private link for ${a.label}', style: text.titleMedium),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
        child: Text(shownLink(base, secret), style: const TextStyle(fontFamily: 'monospace', fontSize: 14)),
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        key: const Key('ai-copy-link'),
        onPressed: () => _copy(aiLink(base, secret), 'Link copied'),
        icon: const Icon(Icons.copy),
        label: const Text('Copy link'),
      ),
      const SizedBox(height: 8),
      const Text('This link works like a password. Do not post it or send it to anyone. It is shown only now: if you lose it, connect again to make a new one.'),
      const Divider(height: 32),
      Text('Now, in ${a.label}', style: text.titleMedium),
      const SizedBox(height: 8),
      for (var i = 0; i < a.steps.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(radius: 12, child: Text('${i + 1}', style: const TextStyle(fontSize: 13))),
            const SizedBox(width: 12),
            Expanded(child: Text(a.steps[i])),
          ]),
        ),
      OutlinedButton.icon(
        key: const Key('ai-open-site'),
        onPressed: () => launchUrl(Uri.parse(a.site), mode: LaunchMode.externalApplication),
        icon: const Icon(Icons.open_in_new),
        label: Text('Open ${a.label}'),
      ),
      if (a.note != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(a.note!, style: text.bodySmall)),
      if (a == Assistant.gemini) ...[
        const Divider(height: 32),
        Text('Or on a computer', style: text.titleMedium),
        const SizedBox(height: 4),
        const Text('The Gemini command-line tool always works. Open a terminal on your computer, paste this, press Enter, then type gemini.'),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('ai-copy-command'),
          onPressed: () => _copy(geminiCommand(base, secret), 'Command copied'),
          icon: const Icon(Icons.terminal),
          label: const Text('Copy the command'),
        ),
      ],
      const Divider(height: 32),
      Text('Try it', style: text.titleMedium),
      const SizedBox(height: 4),
      const Text('In a new chat, say: "Add to ToDoz: buy milk tomorrow 5pm". The task appears in ToDoz after its next sync. Say your time zone once, so "tomorrow" is your tomorrow.'),
    ];
  }
}
