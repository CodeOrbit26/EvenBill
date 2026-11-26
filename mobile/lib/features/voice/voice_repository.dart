import 'dart:async';
import '../../core/constants/api_constants.dart';
import '../../core/network/api_client.dart';
import 'voice_models.dart';

abstract class VoiceSessionRepository {
  Future<VoiceSessionCredentials> createSession({
    VoiceLanguage preferredLanguage = VoiceLanguage.auto,
    String? clientPlatform,
  });

  Future<void> endSession(String sessionId, {String? callId});
}

class ApiVoiceSessionRepository implements VoiceSessionRepository {
  final ApiClient apiClient;

  ApiVoiceSessionRepository({required this.apiClient});

  @override
  Future<VoiceSessionCredentials> createSession({
    VoiceLanguage preferredLanguage = VoiceLanguage.auto,
    String? clientPlatform,
  }) async {
    final res = await apiClient
        .post(
          ApiConstants.voiceSessions,
          data: <String, dynamic>{
            'preferred_language': preferredLanguage.apiValue,
            if (clientPlatform != null && clientPlatform.isNotEmpty)
              'client_platform': clientPlatform,
          },
        )
        .timeout(const Duration(seconds: 20));

    final payload = res is Map<String, dynamic> && res.containsKey('data')
        ? res['data'] as Map<String, dynamic>
        : res as Map<String, dynamic>;
    return VoiceSessionCredentials.fromJson(payload);
  }

  @override
  Future<void> endSession(String sessionId, {String? callId}) async {
    await apiClient
        .post(
          ApiConstants.voiceSessionEnd(sessionId),
          data: <String, dynamic>{
            if (callId != null && callId.isNotEmpty) 'call_id': callId,
          },
        )
        .timeout(const Duration(seconds: 10));
  }
}
