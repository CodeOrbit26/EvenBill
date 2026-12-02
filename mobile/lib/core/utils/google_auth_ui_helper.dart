import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../di/injection.dart';
import '../models/user_model.dart';
import '../network/api_client.dart';
import '../providers/auth_provider.dart';
import '../repositories/auth_repository.dart';
import '../widgets/feedback/app_snackbar.dart';

/// Shared handler for Google Sign-In / Sign-Up buttons so new users and
/// returning users share identical cancellation, browser-OAuth fallback,
/// conflict, and network-error handling.
Future<UserModel?> performGoogleAuthFlow({
  required BuildContext context,
  required WidgetRef ref,
  required String welcomePrefix,
}) async {
  try {
    UserModel? user;
    try {
      user = await ref.read(authProvider.notifier).authenticateWithGoogle();
    } catch (e) {
      if (e.toString().contains('ProviderScope')) {
        user = await Injection.authRepository.authenticateWithGoogle();
      } else {
        rethrow;
      }
    }

    if (user == null) {
      return null;
    }

    if (context.mounted) {
      AppSnackbar.showSuccess(context, '$welcomePrefix, ${user.fullName}!');
    }
    return user;
  } on OAuthBrowserFlowPendingException catch (e) {
    if (context.mounted) {
      AppSnackbar.showInfo(context, e.message);
    }
    return null;
  } catch (e) {
    if (context.mounted) {
      final msg = e is ApiException ? e.message : e.toString();
      AppSnackbar.showError(context, msg);
    }
    return null;
  }
}
