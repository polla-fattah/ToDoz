/// How the Android home-screen widget looks and what it lists. Kept apart from the drawing code so the
/// settings screen can preview it and tests can check it. The native widget only applies the numbers it gets.
library;

import 'dart:ui' show Color;

import '../data/repository.dart';

/// The colours of one look. All are ARGB; [bg] is blended with the widget's own transparency.
class WidgetColors {
  const WidgetColors({
    required this.bg,
    required this.text,
    required this.dim,
    required this.line,
    required this.accent,
    required this.late,
    required this.today,
    required this.soon,
  });

  final int bg, text, dim, line, accent, late, today, soon;

  Map<String, int> toJson() => {'bg': bg, 'text': text, 'dim': dim, 'line': line, 'accent': accent, 'late': late, 'today': today, 'soon': soon};
}

enum WidgetPalette {
  auto('Match the phone'),
  dark('Dark'),
  black('Black'),
  light('Light'),
  blue('Blue'),
  green('Green'),
  rose('Rose'),
  plum('Plum');

  const WidgetPalette(this.label);
  final String label;

  /// What the swatch in the settings shows (the dark side for [auto]).
  Color get swatch => Color(_colors(this, dark: true).bg);

  WidgetColors colors({required bool dark}) => _colors(this, dark: dark);
}

const _darkText = WidgetColors(
  bg: 0xFF202124,
  text: 0xFFF1F3F4,
  dim: 0xFFA8ADB3,
  line: 0x33FFFFFF,
  accent: 0xFFFF7A6B,
  late: 0xFFFF7A6B,
  today: 0xFF6FCF7F,
  soon: 0xFFF2A65A,
);

const _lightText = WidgetColors(
  bg: 0xFFFFFFFF,
  text: 0xFF202124,
  dim: 0xFF5F6368,
  line: 0x1F000000,
  accent: 0xFFD1453B,
  late: 0xFFD1453B,
  today: 0xFF058527,
  soon: 0xFFB35C00,
);

WidgetColors _tinted(WidgetColors base, int bg, {int? accent, int? dim}) => WidgetColors(
      bg: bg,
      text: base.text,
      dim: dim ?? base.dim,
      line: base.line,
      accent: accent ?? base.accent,
      late: base.late,
      today: base.today,
      soon: base.soon,
    );

WidgetColors _colors(WidgetPalette p, {required bool dark}) => switch (p) {
      WidgetPalette.auto => dark ? _darkText : _lightText,
      WidgetPalette.dark => _darkText,
      WidgetPalette.light => _lightText,
      WidgetPalette.black => _tinted(_darkText, 0xFF000000),
      WidgetPalette.blue => _tinted(_darkText, 0xFF16324F, accent: 0xFF7CC0FF, dim: 0xFFA9C2DD),
      WidgetPalette.green => _tinted(_darkText, 0xFF14382A, accent: 0xFF7FD99A, dim: 0xFFA7C9B4),
      WidgetPalette.rose => _tinted(_darkText, 0xFF3D1F2C, accent: 0xFFFF8FB1, dim: 0xFFD0AEBB),
      WidgetPalette.plum => _tinted(_darkText, 0xFF2D2144, accent: 0xFFC3A2FF, dim: 0xFFBFB2D8),
    };

/// Which tasks the widget lists. The title in its header follows this.
enum WidgetSource {
  today('Today', 'Overdue and due today'),
  week('Next 7 days', 'Overdue, today and the next week'),
  inbox('Inbox', 'Everything in the Inbox');

  const WidgetSource(this.title, this.hint);
  final String title;
  final String hint;

  WidgetSource get next => values[(index + 1) % values.length];
}

class WidgetStyle {
  const WidgetStyle({
    this.palette = WidgetPalette.dark,
    this.opacity = 90,
    this.textSize = 1,
    this.group = true,
    this.source = WidgetSource.today,
  });

  final WidgetPalette palette;

  /// How solid the background is, 20 to 100 percent.
  final int opacity;

  /// 0 small, 1 normal, 2 large.
  final int textSize;

  /// Put each project's tasks under its name.
  final bool group;
  final WidgetSource source;

  static const textSizeLabels = ['Small', 'Normal', 'Large'];

  WidgetStyle copyWith({WidgetPalette? palette, int? opacity, int? textSize, bool? group, WidgetSource? source}) => WidgetStyle(
        palette: palette ?? this.palette,
        opacity: (opacity ?? this.opacity).clamp(20, 100),
        textSize: (textSize ?? this.textSize).clamp(0, 2),
        group: group ?? this.group,
        source: source ?? this.source,
      );

  /// What the native widget gets: plain numbers, with both the light and dark colours when it follows the phone.
  Map<String, Object?> toJson() => {
        'auto': palette == WidgetPalette.auto,
        'colors': palette.colors(dark: false).toJson(),
        'colorsDark': palette.colors(dark: true).toJson(),
        'opacity': opacity,
        'textSize': textSize,
        'group': group,
      };

  static const _k = (palette: 'widget.palette', opacity: 'widget.opacity', size: 'widget.textSize', group: 'widget.group', source: 'widget.source');

  static Future<WidgetStyle> load(Repo repo) async {
    final p = await repo.getSetting(_k.palette);
    final o = await repo.getSetting(_k.opacity);
    final s = await repo.getSetting(_k.size);
    final g = await repo.getSetting(_k.group);
    final src = await repo.getSetting(_k.source);
    return WidgetStyle(
      palette: WidgetPalette.values.where((x) => x.name == p).firstOrNull ?? WidgetPalette.dark,
      opacity: (int.tryParse(o ?? '') ?? 90).clamp(20, 100),
      textSize: (int.tryParse(s ?? '') ?? 1).clamp(0, 2),
      group: g != 'false',
      source: WidgetSource.values.where((x) => x.name == src).firstOrNull ?? WidgetSource.today,
    );
  }

  Future<void> save(Repo repo) async {
    await repo.setSetting(_k.palette, palette.name);
    await repo.setSetting(_k.opacity, '$opacity');
    await repo.setSetting(_k.size, '$textSize');
    await repo.setSetting(_k.group, '$group');
    await repo.setSetting(_k.source, source.name);
  }

  /// Watches the settings so the widget can redraw when one changes.
  /// Emits once to begin with and then only when one of the widget's own settings really changes.
  static Stream<void> changes(Repo repo) =>
      repo.watchSettingsWithPrefix('widget.').map((rows) => ([for (final r in rows) '${r.key}=${r.value}']..sort()).join('|')).distinct().map((_) {});
}
