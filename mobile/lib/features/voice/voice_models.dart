import 'package:flutter/foundation.dart';

enum VoiceLanguage {
  auto('auto', 'Auto', 'Hindi · English · Hinglish'),
  en('en', 'English', 'English'),
  hi('hi', 'हिन्दी', 'Hindi'),
  hinglish('hinglish', 'Hinglish', 'Hindi + English');

  final String apiValue;
  final String shortLabel;
  final String description;

  const VoiceLanguage(this.apiValue, this.shortLabel, this.description);
}

enum VoiceConnectionState {
  idle,
  checkingPermission,
  permissionDenied,
  creatingSession,
  connecting,
  connected,
  listening,
  speaking,
  error,
  disconnected,
}

enum VoiceSpeaker { user, assistant }

@immutable
class VoiceTranscriptEntry {
  final String id;
  final VoiceSpeaker speaker;
  final String text;
  final bool isFinal;
  final DateTime timestamp;

  const VoiceTranscriptEntry({
    required this.id,
    required this.speaker,
    required this.text,
    required this.isFinal,
    required this.timestamp,
  });

  VoiceTranscriptEntry copyWith({
    String? text,
    bool? isFinal,
    DateTime? timestamp,
  }) {
    return VoiceTranscriptEntry(
      id: id,
      speaker: speaker,
      text: text ?? this.text,
      isFinal: isFinal ?? this.isFinal,
      timestamp: timestamp ?? this.timestamp,
    );
  }
}

@immutable
class VoiceQuotaInfo {
  final String plan;
  final int? dailyLimit;
  final int usedToday;
  final int? remainingToday;

  const VoiceQuotaInfo({
    required this.plan,
    this.dailyLimit,
    required this.usedToday,
    this.remainingToday,
  });

  factory VoiceQuotaInfo.fromJson(Map<String, dynamic> json) {
    return VoiceQuotaInfo(
      plan: (json['plan'] ?? 'FREE').toString(),
      dailyLimit: (json['daily_limit'] as num?)?.toInt(),
      usedToday: (json['used_today'] as num?)?.toInt() ?? 0,
      remainingToday: (json['remaining_today'] as num?)?.toInt(),
    );
  }
}

class VoiceSessionCredentials {
  final String sessionId;
  final String provider;
  final String transport;
  String? _clientSecret;
  final DateTime expiresAt;
  final int expiresInSeconds;
  final String webrtcUrl;
  final String model;
  final String dataChannelName;
  final List<String> supportedLanguages;
  final String preferredLanguage;
  final bool phase1ReadOnly;
  final String privacyNotice;
  final VoiceQuotaInfo quota;

  VoiceSessionCredentials({
    required this.sessionId,
    required this.provider,
    required this.transport,
    required String clientSecret,
    required this.expiresAt,
    required this.expiresInSeconds,
    required this.webrtcUrl,
    required this.model,
    required this.dataChannelName,
    required this.supportedLanguages,
    required this.preferredLanguage,
    required this.phase1ReadOnly,
    required this.privacyNotice,
    required this.quota,
  }) : _clientSecret = clientSecret;

  String? get clientSecret => _clientSecret;

  bool get hasSecret => _clientSecret != null && _clientSecret!.isNotEmpty;

  /// Clears short-lived ephemeral credential from RAM once WebRTC SDP handshake finishes.
  void clearSecret() {
    _clientSecret = null;
  }

  factory VoiceSessionCredentials.fromJson(Map<String, dynamic> json) {
    final quotaJson = json['quota'] is Map<String, dynamic>
        ? json['quota'] as Map<String, dynamic>
        : const <String, dynamic>{};

    return VoiceSessionCredentials(
      sessionId: (json['session_id'] ?? '').toString(),
      provider: (json['provider'] ?? 'openai_realtime').toString(),
      transport: (json['transport'] ?? 'webrtc').toString(),
      clientSecret: (json['client_secret'] ?? '').toString(),
      expiresAt: DateTime.tryParse((json['expires_at'] ?? '').toString()) ??
          DateTime.now().toUtc().add(const Duration(seconds: 180)),
      expiresInSeconds: (json['expires_in_seconds'] as num?)?.toInt() ?? 180,
      webrtcUrl:
          (json['webrtc_url'] ?? 'https://api.openai.com/v1/realtime/calls')
              .toString(),
      model: (json['model'] ?? 'gpt-realtime').toString(),
      dataChannelName: (json['data_channel_name'] ?? 'oai-events').toString(),
      supportedLanguages: (json['supported_languages'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const ['en', 'hi', 'hinglish'],
      preferredLanguage: (json['preferred_language'] ?? 'auto').toString(),
      phase1ReadOnly: json['phase1_read_only'] as bool? ?? true,
      privacyNotice: (json['privacy_notice'] ??
              'Temporary audio processing only. Zero audio stored.')
          .toString(),
      quota: VoiceQuotaInfo.fromJson(quotaJson),
    );
  }
}

@immutable
class VoicePermissionResult {
  final bool isGranted;
  final bool isPermanentlyDenied;

  const VoicePermissionResult({
    required this.isGranted,
    this.isPermanentlyDenied = false,
  });
}
