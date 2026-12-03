import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../di/injection.dart';

ThemeMode parseThemeModeName(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'dark':
      return ThemeMode.dark;
    case 'system':
      return ThemeMode.system;
    case 'light':
    default:
      return ThemeMode.light;
  }
}

/// Overridable initial theme resolved before runApp so dark/system theme renders immediately.
final initialThemeModeProvider = Provider<ThemeMode>((ref) => ThemeMode.light);

/// Riverpod Notifier for managing and persisting app ThemeMode (Light, Dark, System)
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(initialThemeModeProvider);

  Future<void> setThemeMode(ThemeMode mode) async {
    state = mode;
    await Injection.tokenStorage.saveThemeMode(mode.name);
  }

  Future<void> toggleTheme() async {
    final next = state == ThemeMode.light ? ThemeMode.dark : ThemeMode.light;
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
