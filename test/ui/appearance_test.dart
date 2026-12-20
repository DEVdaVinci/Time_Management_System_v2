import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/data/appearance_store.dart';
import 'package:time_management_system/ui/appearance.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
}

void main() {
  test(
      'both grayscale brightness modes have neutral surfaces and readable semantic colors',
      () {
    for (final brightness in Brightness.values) {
      for (final accent in AppearanceAccent.values) {
        final scheme = appearanceTheme(brightness, accent).colorScheme;
        for (final pair in [
          (scheme.onSurface, scheme.surface),
          (scheme.onSurfaceVariant, scheme.surface),
          (scheme.onPrimary, scheme.primary),
          (scheme.onPrimaryContainer, scheme.primaryContainer),
          (scheme.onSecondaryContainer, scheme.secondaryContainer),
          (scheme.onError, scheme.error),
          (scheme.onErrorContainer, scheme.errorContainer),
        ]) {
          expect(contrast(pair.$1, pair.$2), greaterThanOrEqualTo(4.5),
              reason: '$brightness $accent: $pair');
        }
        for (final color in [
          scheme.surface,
          scheme.surfaceContainerLow,
          scheme.onSurface
        ]) {
          expect(color.red, color.green);
          expect(color.green, color.blue);
        }
        if (accent == AppearanceAccent.grayscale) {
          for (final color in [
            scheme.primary,
            scheme.primaryContainer,
            scheme.secondary
          ]) {
            expect(color.red, color.green);
            expect(color.green, color.blue);
          }
        }
      }
    }
  });
  testWidgets(
      'appearance controls save mode and accent and remain readable in dark theme',
      (tester) async {
    var preferences = const AppearancePreferences();
    await tester.pumpWidget(StatefulBuilder(
        builder: (context, rebuild) => MaterialApp(
              theme: appearanceTheme(Brightness.light, preferences.accent),
              darkTheme: appearanceTheme(Brightness.dark, preferences.accent),
              themeMode: appearanceThemeMode(preferences.mode),
              home: AppearanceHome(
                  initial: preferences,
                  onSave: (value) async {
                    rebuild(() => preferences = value);
                  }),
            )));
    await tester.pumpAndSettle();
    expect(find.text('Grayscale'), findsOneWidget);
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(preferences.mode, AppearanceMode.dark);
    expect(Theme.of(tester.element(find.text('Preview'))).brightness,
        Brightness.dark);
    await tester.tap(find.text('Slate blue'));
    await tester.pumpAndSettle();
    expect(preferences.accent, AppearanceAccent.slate);
    expect(
        Theme.of(tester.element(find.text('Preview'))).colorScheme.primary,
        appearanceTheme(Brightness.dark, AppearanceAccent.slate)
            .colorScheme
            .primary);
    expect(tester.takeException(), isNull);
  });
}
