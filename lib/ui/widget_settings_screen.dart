import 'package:flutter/material.dart';

import '../platform/widget_style.dart';
import 'catalog.dart';

/// Settings > Home-screen widget: what the Android widget lists and how it looks. Every change is saved at once
/// and the widget on the home screen redraws (TodayWidget watches the `widget.*` settings).
class WidgetSettingsScreen extends StatefulWidget {
  const WidgetSettingsScreen({super.key});

  @override
  State<WidgetSettingsScreen> createState() => _WidgetSettingsScreenState();
}

class _WidgetSettingsScreenState extends State<WidgetSettingsScreen> {
  WidgetStyle? _style;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_style == null) {
      WidgetStyle.load(AppScope.of(context).repo).then((s) {
        if (mounted) setState(() => _style = s);
      });
    }
  }

  void _change(WidgetStyle next) {
    setState(() => _style = next);
    next.save(AppScope.of(context).repo);
  }

  @override
  Widget build(BuildContext context) {
    final style = _style;
    return Scaffold(
      appBar: AppBar(title: const Text('Home-screen widget')),
      body: style == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.only(bottom: 32), children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), child: _Preview(style: style)),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Add the widget from your phone\'s home screen: touch and hold, then Widgets, then ToDoz. Tap its title to switch lists.'),
              ),
              const _Heading('Shows'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SegmentedButton<WidgetSource>(
                  key: const Key('widget-source'),
                  showSelectedIcon: false,
                  segments: [for (final s in WidgetSource.values) ButtonSegment(value: s, label: Text(s.title))],
                  selected: {style.source},
                  onSelectionChanged: (s) => _change(style.copyWith(source: s.first)),
                ),
              ),
              Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 0), child: Text(style.source.hint, style: Theme.of(context).textTheme.bodySmall)),
              SwitchListTile(
                key: const Key('widget-group'),
                title: const Text('Group by project'),
                subtitle: const Text('Each project\'s tasks under its name'),
                value: style.group,
                onChanged: (v) => _change(style.copyWith(group: v)),
              ),
              const _Heading('Colour'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(spacing: 12, runSpacing: 12, children: [
                  for (final p in WidgetPalette.values) _Swatch(palette: p, selected: p == style.palette, onTap: () => _change(style.copyWith(palette: p))),
                ]),
              ),
              const _Heading('Background opacity'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  Expanded(
                    child: Slider(
                      key: const Key('widget-opacity'),
                      min: 20,
                      max: 100,
                      divisions: 16,
                      label: '${style.opacity}%',
                      value: style.opacity.toDouble(),
                      onChanged: (v) => setState(() => _style = style.copyWith(opacity: v.round())),
                      onChangeEnd: (v) => _change(style.copyWith(opacity: v.round())),
                    ),
                  ),
                  SizedBox(width: 48, child: Text('${style.opacity}%', textAlign: TextAlign.end)),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('Lower is more see-through: the wallpaper shows behind the widget.', style: Theme.of(context).textTheme.bodySmall),
              ),
              const _Heading('Text size'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SegmentedButton<int>(
                  key: const Key('widget-text-size'),
                  segments: [for (var i = 0; i < WidgetStyle.textSizeLabels.length; i++) ButtonSegment(value: i, label: Text(WidgetStyle.textSizeLabels[i]))],
                  selected: {style.textSize},
                  onSelectionChanged: (s) => _change(style.copyWith(textSize: s.first)),
                ),
              ),
            ]),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.palette, required this.selected, required this.onTap});
  final WidgetPalette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final auto = palette == WidgetPalette.auto;
    return Semantics(
      label: palette.label,
      selected: selected,
      button: true,
      child: InkResponse(
        key: Key('widget-palette-${palette.name}'),
        onTap: onTap,
        radius: 32,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: auto ? null : palette.swatch,
              gradient: auto ? const LinearGradient(colors: [Color(0xFFFFFFFF), Color(0xFF202124)], stops: [0.5, 0.5]) : null,
              border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 3 : 1),
            ),
            child: selected ? Icon(Icons.check, color: auto ? scheme.primary : Colors.white) : null,
          ),
          const SizedBox(height: 4),
          Text(palette.label, style: Theme.of(context).textTheme.labelSmall),
        ]),
      ),
    );
  }
}

/// A drawing of the widget with sample tasks, over a patterned background so the transparency can be seen.
class _Preview extends StatelessWidget {
  const _Preview({required this.style});
  final WidgetStyle style;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = style.palette.colors(dark: dark);
    final scale = const [0.88, 1.0, 1.15][style.textSize];
    Widget row(String title, String due, Color dueColour, String project) => Container(
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Color(c.line)))),
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(children: [
            Icon(Icons.radio_button_unchecked, size: 22, color: Color(c.dim)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Color(c.text), fontSize: 14 * scale)),
                Text(due, style: TextStyle(color: dueColour, fontSize: 11 * scale)),
              ]),
            ),
            if (!style.group) Text(project, style: TextStyle(color: Color(c.dim), fontSize: 11 * scale)),
          ]),
        );

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 320,
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [Color(0xFF2BA4A0), Color(0xFFE8B04A), Color(0xFFC0504D)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        padding: const EdgeInsets.all(12),
        child: Container(
          decoration: BoxDecoration(color: Color(c.bg).withValues(alpha: style.opacity / 100), borderRadius: BorderRadius.circular(18)),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(style.source.title, style: TextStyle(color: Color(c.accent), fontSize: 18 * scale, fontWeight: FontWeight.w700)),
              Icon(Icons.keyboard_arrow_down, color: Color(c.accent)),
              const Spacer(),
              Icon(Icons.add_circle, color: Color(c.accent), size: 30),
            ]),
            if (style.group) Padding(padding: const EdgeInsets.only(top: 4, bottom: 2), child: Text('Inbox', style: TextStyle(color: Color(c.text), fontWeight: FontWeight.w700, fontSize: 13 * scale))),
            row('Pay the rent', 'Nov 15', Color(c.late), 'Inbox'),
            row('Call the dentist', 'Today 17:00', Color(c.today), 'Inbox'),
            if (style.group) Padding(padding: const EdgeInsets.only(top: 4, bottom: 2), child: Text('Work', style: TextStyle(color: Color(c.text), fontWeight: FontWeight.w700, fontSize: 13 * scale))),
            row('Send the report', 'Tomorrow', Color(c.soon), 'Work'),
          ]),
        ),
      ),
    );
  }
}
