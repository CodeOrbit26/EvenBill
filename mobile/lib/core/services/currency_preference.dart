import 'package:flutter/foundation.dart';

import '../constants/currency_constants.dart';
import '../models/user_model.dart';
import '../network/token_storage.dart';

/// Reactive single source of truth for the authenticated user's default currency.
class CurrencyPreference {
  final TokenStorage _tokenStorage;
  final ValueNotifier<String> notifier = ValueNotifier<String>(
    CurrencyConstants.defaultCurrency,
  );
  bool _hasExplicitUserCurrency = false;

  CurrencyPreference({required TokenStorage tokenStorage})
    : _tokenStorage = tokenStorage;

  String get current => notifier.value;
  bool get hasExplicitUserCurrency => _hasExplicitUserCurrency;

  /// Resolves the best available default currency synchronously without triggering I/O.
  String resolveSync({UserModel? user, String? explicitOverride}) {
    if (explicitOverride != null && explicitOverride.trim().isNotEmpty) {
      return CurrencyConstants.normalize(explicitOverride);
    }
    if (user != null && user.defaultCurrency.trim().isNotEmpty) {
      return CurrencyConstants.normalize(user.defaultCurrency);
    }
    return notifier.value;
  }

  /// Resolves and synchronizes persisted currency from user state or secure storage.
  Future<String> load({UserModel? user}) async {
    if (user != null && user.defaultCurrency.trim().isNotEmpty) {
      syncFromUser(user);
      return notifier.value;
    }

    try {
      final cachedUser = await _tokenStorage.getCachedUser();
      if (cachedUser != null && cachedUser.defaultCurrency.trim().isNotEmpty) {
        syncFromUser(cachedUser);
        return notifier.value;
      }

      final stored = await _tokenStorage.getDefaultCurrency(
        userId: cachedUser?.id,
      );
      if (stored != null && stored.trim().isNotEmpty) {
        final normalized = CurrencyConstants.normalize(stored);
        _hasExplicitUserCurrency = true;
        if (notifier.value != normalized) {
          notifier.value = normalized;
        }
        return normalized;
      }
    } catch (_) {}

    return notifier.value;
  }

  void syncFromUser(UserModel? user) {
    if (user == null || user.defaultCurrency.trim().isEmpty) return;
    final normalized = CurrencyConstants.normalize(user.defaultCurrency);
    _hasExplicitUserCurrency = true;
    if (notifier.value != normalized) {
      notifier.value = normalized;
    }
  }

  Future<void> setCurrency(String currency, {bool persist = true}) async {
    final normalized = CurrencyConstants.normalize(currency);
    _hasExplicitUserCurrency = true;
    if (notifier.value != normalized) {
      notifier.value = normalized;
    }
    if (persist) {
      final cached = await _tokenStorage.getCachedUser();
      await _tokenStorage.saveDefaultCurrency(normalized, userId: cached?.id);
      if (cached != null && cached.defaultCurrency != normalized) {
        await _tokenStorage.saveUser(
          cached.copyWith(defaultCurrency: normalized),
        );
      }
    }
  }

  void clear() {
    _hasExplicitUserCurrency = false;
    notifier.value = CurrencyConstants.defaultCurrency;
  }
}
