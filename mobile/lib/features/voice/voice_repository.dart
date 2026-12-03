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

  Future<VoiceTurnResult> interpretTurn(
    String sessionId, {
    required String utterance,
    String? timezoneName,
    int? utcOffsetMinutes,
  });

  Future<VoiceExpenseDraft?> getDraft(String sessionId);

  Future<VoiceExpenseDraft> cancelDraft(String sessionId);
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

  @override
  Future<VoiceTurnResult> interpretTurn(
    String sessionId, {
    required String utterance,
    String? timezoneName,
    int? utcOffsetMinutes,
  }) async {
    final res = await apiClient
        .post(
          ApiConstants.voiceSessionTurns(sessionId),
          data: <String, dynamic>{
            'utterance': utterance,
            if (timezoneName != null && timezoneName.isNotEmpty)
              'timezone_name': timezoneName,
            'utc_offset_minutes': ?utcOffsetMinutes,
          },
        )
        .timeout(const Duration(seconds: 20));

    final payload = res is Map<String, dynamic> && res.containsKey('data')
        ? res['data'] as Map<String, dynamic>
        : res as Map<String, dynamic>;
    return VoiceTurnResult.fromJson(payload);
  }

  @override
  Future<VoiceExpenseDraft?> getDraft(String sessionId) async {
    final res = await apiClient
        .get(ApiConstants.voiceSessionDraft(sessionId))
        .timeout(const Duration(seconds: 10));
    if (res == null) return null;
    final payload = res is Map<String, dynamic> && res.containsKey('data')
        ? res['data'] as Map<String, dynamic>?
        : res as Map<String, dynamic>?;
    return payload == null ? null : VoiceExpenseDraft.fromJson(payload);
  }

  @override
  Future<VoiceExpenseDraft> cancelDraft(String sessionId) async {
    final res = await apiClient
        .post(
          ApiConstants.voiceSessionDraftCancel(sessionId),
          data: const <String, dynamic>{},
        )
        .timeout(const Duration(seconds: 10));
    final payload = res is Map<String, dynamic> && res.containsKey('data')
        ? res['data'] as Map<String, dynamic>
        : res as Map<String, dynamic>;
    return VoiceExpenseDraft.fromJson(payload);
  }
}
