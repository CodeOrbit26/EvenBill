import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../di/injection.dart';

ThemeMode parseThemeModeName(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'dark':
      return ThemeMode.dark;
    case 'light':
      return ThemeMode.light;
    case 'system':
    default:
      return ThemeMode.system;
  }
}

/// Overridable initial theme resolved before runApp so system/light/dark theme renders immediately.
final initialThemeModeProvider = Provider<ThemeMode>((ref) => ThemeMode.system);

/// Riverpod Notifier for managing and persisting app ThemeMode (Light, Dark, System)
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(initialThemeModeProvider);

  Future<void> setThemeMode(ThemeMode mode) async {
    state = mode;
    await Injection.tokenStorage.saveThemeMode(mode.name);
  }

  Future<void> toggleTheme() async {
    final next = state == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    await setThemeMode(next);
  }

  Future<void> loadSavedTheme() async {
    final raw = await Injection.tokenStorage.getThemeMode();
    if (raw != null && raw.isNotEmpty) {
      state = parseThemeModeName(raw);
    }
  }
}

/// Global provider for the active theme mode
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);
