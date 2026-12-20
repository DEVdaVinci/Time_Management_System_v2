import 'package:flutter/material.dart';
import '../data/appearance_store.dart';

ThemeMode appearanceThemeMode(AppearanceMode mode) {
  switch (mode) {
    case AppearanceMode.system:
      return ThemeMode.system;
    case AppearanceMode.light:
      return ThemeMode.light;
    case AppearanceMode.dark:
      return ThemeMode.dark;
  }
}

/// A neutral, low-noise theme. Accent selection changes emphasis, while
/// surfaces, typography, dividers and inactive controls remain grayscale.
ThemeData appearanceTheme(Brightness brightness, AppearanceAccent accent) {
  final dark = brightness == Brightness.dark;
  const white = Color(0xFFFFFFFF);
  const black = Color(0xFF121212);
  final surface = dark ? const Color(0xFF101010) : const Color(0xFFFAFAFA);
  final onSurface = dark ? const Color(0xFFF4F4F4) : const Color(0xFF191919);
  final variant = dark ? const Color(0xFFC3C3C3) : const Color(0xFF555555);
  final primary = switch (accent) {
    AppearanceAccent.grayscale =>
      dark ? const Color(0xFFEAEAEA) : const Color(0xFF252525),
    AppearanceAccent.slate =>
      dark ? const Color(0xFFB3CDEC) : const Color(0xFF2B5077),
    AppearanceAccent.violet =>
      dark ? const Color(0xFFD2BFF0) : const Color(0xFF634481),
  };
  final container = switch (accent) {
    AppearanceAccent.grayscale =>
      dark ? const Color(0xFF333333) : const Color(0xFFE8E8E8),
    AppearanceAccent.slate =>
      dark ? const Color(0xFF253B53) : const Color(0xFFDEE8F2),
    AppearanceAccent.violet =>
      dark ? const Color(0xFF3A2C51) : const Color(0xFFEDE5F6),
  };
  final onPrimary = dark ? black : white;
  final scheme =
      ColorScheme.fromSeed(seedColor: primary, brightness: brightness).copyWith(
    primary: primary,
    onPrimary: onPrimary,
    primaryContainer: container,
    onPrimaryContainer: onSurface,
    secondary: primary,
    onSecondary: onPrimary,
    secondaryContainer: container,
    onSecondaryContainer: onSurface,
    tertiary: primary,
    onTertiary: onPrimary,
    tertiaryContainer: container,
    onTertiaryContainer: onSurface,
    error: dark ? const Color(0xFFFFB4B4) : const Color(0xFF9A2424),
    onError: dark ? const Color(0xFF5A0000) : white,
    errorContainer: dark ? const Color(0xFF512424) : const Color(0xFFFFE3E3),
    onErrorContainer: dark ? const Color(0xFFFFD3D3) : const Color(0xFF641111),
    surface: surface,
    onSurface: onSurface,
    onSurfaceVariant: variant,
    outline: dark ? const Color(0xFF8C8C8C) : const Color(0xFF717171),
    outlineVariant: dark ? const Color(0xFF434343) : const Color(0xFFC8C8C8),
    inverseSurface: dark ? const Color(0xFFF2F2F2) : const Color(0xFF242424),
    onInverseSurface: dark ? black : white,
    inversePrimary: dark ? const Color(0xFF363636) : const Color(0xFFE5E5E5),
    surfaceContainerLowest: dark ? const Color(0xFF0A0A0A) : white,
    surfaceContainerLow:
        dark ? const Color(0xFF181818) : const Color(0xFFF4F4F4),
    surfaceContainer: dark ? const Color(0xFF202020) : const Color(0xFFEEEEEE),
    surfaceContainerHigh:
        dark ? const Color(0xFF2A2A2A) : const Color(0xFFE6E6E6),
    surfaceContainerHighest:
        dark ? const Color(0xFF353535) : const Color(0xFFDEDEDE),
    surfaceDim: dark ? const Color(0xFF101010) : const Color(0xFFE0E0E0),
    surfaceBright: dark ? const Color(0xFF353535) : const Color(0xFFFAFAFA),
    surfaceTint: Colors.transparent,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: surface,
    dividerColor: scheme.outlineVariant,
    appBarTheme: AppBarTheme(
        backgroundColor: surface,
        foregroundColor: onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent),
    navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        surfaceTintColor: Colors.transparent),
    cardTheme: CardTheme(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: scheme.outlineVariant, width: 0.6))),
  );
}

class AppearanceHome extends StatefulWidget {
  const AppearanceHome(
      {super.key, required this.initial, required this.onSave});
  final AppearancePreferences initial;
  final Future<void> Function(AppearancePreferences) onSave;
  @override
  State<AppearanceHome> createState() => _AppearanceHomeState();
}

class _AppearanceHomeState extends State<AppearanceHome> {
  late AppearancePreferences value = widget.initial;
  bool saving = false;

  Future<void> _change(AppearancePreferences next) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await widget.onSave(next);
      if (mounted) setState(() => value = next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not save appearance. Try again.')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Appearance')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text('Theme mode', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        for (final mode in AppearanceMode.values)
          RadioListTile<AppearanceMode>(
              title: Text(switch (mode) {
                AppearanceMode.system => 'Follow device',
                AppearanceMode.light => 'Light',
                AppearanceMode.dark => 'Dark'
              }),
              subtitle: mode == AppearanceMode.system
                  ? const Text('Match the system display setting')
                  : null,
              value: mode,
              groupValue: value.mode,
              onChanged: saving
                  ? null
                  : (next) {
                      if (next != null) {
                        _change(AppearancePreferences(
                            mode: next, accent: value.accent));
                      }
                    }),
        const SizedBox(height: 20),
        Text('Color scheme', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final accent in AppearanceAccent.values)
            ChoiceChip(
              label: Text(switch (accent) {
                AppearanceAccent.grayscale => 'Grayscale',
                AppearanceAccent.slate => 'Slate blue',
                AppearanceAccent.violet => 'Violet'
              }),
              avatar: CircleAvatar(
                  backgroundColor: appearanceTheme(Brightness.light, accent)
                      .colorScheme
                      .primary,
                  child: const SizedBox.shrink()),
              selected: value.accent == accent,
              onSelected: saving
                  ? null
                  : (selected) {
                      if (selected) {
                        _change(AppearancePreferences(
                            mode: value.mode, accent: accent));
                      }
                    },
            ),
        ]),
        const SizedBox(height: 24),
        Text('Preview', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Card(
            color: scheme.primaryContainer,
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Focus time',
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.copyWith(color: scheme.onPrimaryContainer)),
                    Text('Ready for your next task.',
                        style: TextStyle(color: scheme.onPrimaryContainer)),
                  ],
                ))),
      ]),
    );
  }
}
