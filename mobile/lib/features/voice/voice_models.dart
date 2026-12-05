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
  final String? streamUrl;
  final String? voice;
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
    this.streamUrl,
    this.voice,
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

    final transport = (json['transport'] ?? 'webrtc').toString();
    final rawWebrtcUrl = json['webrtc_url'];
    final defaultWebrtcUrl = transport == 'webrtc'
        ? 'https://api.openai.com/v1/realtime/calls'
        : '';

    return VoiceSessionCredentials(
      sessionId: (json['session_id'] ?? '').toString(),
      provider: (json['provider'] ?? 'openai_realtime').toString(),
      transport: transport,
      clientSecret: (json['client_secret'] ?? '').toString(),
      expiresAt:
          DateTime.tryParse((json['expires_at'] ?? '').toString()) ??
          DateTime.now().toUtc().add(const Duration(seconds: 180)),
      expiresInSeconds: (json['expires_in_seconds'] as num?)?.toInt() ?? 180,
      webrtcUrl: rawWebrtcUrl == null
          ? defaultWebrtcUrl
          : rawWebrtcUrl.toString(),
      streamUrl: json['stream_url']?.toString(),
      voice: json['voice']?.toString(),
      model: (json['model'] ?? 'gpt-realtime').toString(),
      dataChannelName: (json['data_channel_name'] ?? 'oai-events').toString(),
      supportedLanguages:
          (json['supported_languages'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const ['en', 'hi', 'hinglish'],
      preferredLanguage: (json['preferred_language'] ?? 'auto').toString(),
      phase1ReadOnly: json['phase1_read_only'] as bool? ?? true,
      privacyNotice:
          (json['privacy_notice'] ??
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

enum VoiceDraftStatus {
  empty,
  needsClarification,
  readyForReview,
  cancelled;

  static VoiceDraftStatus fromApi(Object? raw) {
    switch (raw?.toString().toUpperCase()) {
      case 'NEEDS_CLARIFICATION':
        return VoiceDraftStatus.needsClarification;
      case 'READY_FOR_REVIEW':
        return VoiceDraftStatus.readyForReview;
      case 'CANCELLED':
        return VoiceDraftStatus.cancelled;
      default:
        return VoiceDraftStatus.empty;
    }
  }
}

enum VoiceSplitMethod {
  equal('EQUAL', 'Equal split'),
  exact('EXACT', 'Exact amounts'),
  percentage('PERCENTAGE', 'Percentage split'),
  shares('SHARES', 'Shares split');

  final String apiValue;
  final String displayLabel;

  const VoiceSplitMethod(this.apiValue, this.displayLabel);

  static VoiceSplitMethod fromApi(Object? raw) {
    switch (raw?.toString().toUpperCase()) {
      case 'EXACT':
        return VoiceSplitMethod.exact;
      case 'PERCENTAGE':
        return VoiceSplitMethod.percentage;
      case 'SHARES':
        return VoiceSplitMethod.shares;
      default:
        return VoiceSplitMethod.equal;
    }
  }
}

@immutable
class VoiceDraftGroup {
  final String groupId;
  final String name;
  final String baseCurrency;

  const VoiceDraftGroup({
    required this.groupId,
    required this.name,
    required this.baseCurrency,
  });

  factory VoiceDraftGroup.fromJson(Map<String, dynamic> json) {
    return VoiceDraftGroup(
      groupId: (json['group_id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      baseCurrency: (json['base_currency'] ?? 'INR').toString().toUpperCase(),
    );
  }
}

@immutable
class VoiceDraftEntityRef {
  final String? userId;
  final String name;
  final String? email;
  final bool isCurrentUser;

  const VoiceDraftEntityRef({
    this.userId,
    required this.name,
    this.email,
    this.isCurrentUser = false,
  });

  factory VoiceDraftEntityRef.fromJson(Map<String, dynamic> json) {
    return VoiceDraftEntityRef(
      userId: json['user_id']?.toString(),
      name: (json['name'] ?? 'User').toString(),
      email: json['email']?.toString(),
      isCurrentUser: json['is_current_user'] as bool? ?? false,
    );
  }
}

@immutable
class VoiceAmbiguityCandidate {
  final String id;
  final String displayName;
  final String? hint;

  const VoiceAmbiguityCandidate({
    required this.id,
    required this.displayName,
    this.hint,
  });

  factory VoiceAmbiguityCandidate.fromJson(Map<String, dynamic> json) {
    return VoiceAmbiguityCandidate(
      id: (json['id'] ?? '').toString(),
      displayName: (json['display_name'] ?? '').toString(),
      hint: json['hint']?.toString(),
    );
  }
}

@immutable
class VoiceAmbiguity {
  final String role;
  final String mention;
  final List<VoiceAmbiguityCandidate> candidates;

  const VoiceAmbiguity({
    required this.role,
    required this.mention,
    required this.candidates,
  });

  factory VoiceAmbiguity.fromJson(Map<String, dynamic> json) {
    final rawCandidates = json['candidates'] as List<dynamic>? ?? const [];
    return VoiceAmbiguity(
      role: (json['role'] ?? 'participant').toString(),
      mention: (json['mention'] ?? '').toString(),
      candidates: rawCandidates
          .whereType<Map<String, dynamic>>()
          .map(VoiceAmbiguityCandidate.fromJson)
          .toList(),
    );
  }
}

@immutable
class VoiceDraftPayer {
  final String userId;
  final String name;
  final double amountPaid;
  final bool isCurrentUser;

  const VoiceDraftPayer({
    required this.userId,
    required this.name,
    required this.amountPaid,
    this.isCurrentUser = false,
  });

  factory VoiceDraftPayer.fromJson(Map<String, dynamic> json) {
    return VoiceDraftPayer(
      userId: (json['user_id'] ?? '').toString(),
      name: (json['name'] ?? 'User').toString(),
      amountPaid:
          double.tryParse((json['amount_paid'] ?? '0').toString()) ?? 0.0,
      isCurrentUser: json['is_current_user'] as bool? ?? false,
    );
  }
}

@immutable
class VoiceDraftSplit {
  final String userId;
  final String name;
  final double owedAmount;
  final double? percentage;
  final double? shareQuantity;

  const VoiceDraftSplit({
    required this.userId,
    required this.name,
    required this.owedAmount,
    this.percentage,
    this.shareQuantity,
  });

  factory VoiceDraftSplit.fromJson(Map<String, dynamic> json) {
    return VoiceDraftSplit(
      userId: (json['user_id'] ?? '').toString(),
      name: (json['name'] ?? 'User').toString(),
      owedAmount:
          double.tryParse((json['owed_amount'] ?? '0').toString()) ?? 0.0,
      percentage: json['percentage'] != null
          ? double.tryParse(json['percentage'].toString())
          : null,
      shareQuantity: json['share_quantity'] != null
          ? double.tryParse(json['share_quantity'].toString())
          : null,
    );
  }
}

@immutable
class VoiceExpenseDraft {
  final String draftId;
  final String sessionId;
  final VoiceDraftStatus status;
  final bool draftOnly;
  final double? amount;
  final String currency;
  final String? description;
  final String category;
  final String? expenseDate;
  final String? notes;
  final VoiceDraftGroup? group;
  final VoiceSplitMethod splitMethod;
  final List<VoiceDraftPayer> payers;
  final List<VoiceDraftEntityRef> participants;
  final List<VoiceDraftSplit> splits;
  final List<String> missingFields;
  final List<String> validationErrors;
  final List<VoiceAmbiguity> ambiguities;
  final List<String> unresolvedMentions;
  final String? clarificationQuestion;
  final int turnCount;

  const VoiceExpenseDraft({
    required this.draftId,
    required this.sessionId,
    required this.status,
    this.draftOnly = true,
    this.amount,
    required this.currency,
    this.description,
    this.category = 'GENERAL',
    this.expenseDate,
    this.notes,
    this.group,
    this.splitMethod = VoiceSplitMethod.equal,
    this.payers = const [],
    this.participants = const [],
    this.splits = const [],
    this.missingFields = const [],
    this.validationErrors = const [],
    this.ambiguities = const [],
    this.unresolvedMentions = const [],
    this.clarificationQuestion,
    this.turnCount = 0,
  });

  bool get hasVisibleContent =>
      status == VoiceDraftStatus.needsClarification ||
      status == VoiceDraftStatus.readyForReview;

  bool get isReadyForReview => status == VoiceDraftStatus.readyForReview;

  factory VoiceExpenseDraft.fromJson(Map<String, dynamic> json) {
    return VoiceExpenseDraft(
      draftId: (json['draft_id'] ?? '').toString(),
      sessionId: (json['session_id'] ?? '').toString(),
      status: VoiceDraftStatus.fromApi(json['status']),
      draftOnly: json['draft_only'] as bool? ?? true,
      amount: json['amount'] != null
          ? double.tryParse(json['amount'].toString())
          : null,
      currency: (json['currency'] ?? 'INR').toString().toUpperCase(),
      description: json['description']?.toString(),
      category: (json['category'] ?? 'GENERAL').toString(),
      expenseDate: json['expense_date']?.toString(),
      notes: json['notes']?.toString(),
      group: json['group'] is Map<String, dynamic>
          ? VoiceDraftGroup.fromJson(json['group'] as Map<String, dynamic>)
          : null,
      splitMethod: VoiceSplitMethod.fromApi(json['split_method']),
      payers: (json['payers'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(VoiceDraftPayer.fromJson)
          .toList(),
      participants: (json['participants'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(VoiceDraftEntityRef.fromJson)
          .toList(),
      splits: (json['splits'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(VoiceDraftSplit.fromJson)
          .toList(),
      missingFields: (json['missing_fields'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      validationErrors:
          (json['validation_errors'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(),
      ambiguities: (json['ambiguities'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(VoiceAmbiguity.fromJson)
          .toList(),
      unresolvedMentions:
          (json['unresolved_mentions'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(),
      clarificationQuestion: json['clarification_question']?.toString(),
      turnCount: (json['turn_count'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class VoiceSettlementProposal {
  final String recipientId;
  final String recipientName;
  final double amount;
  final String currency;
  final double? verifiedOwedAmount;
  final VoiceDraftGroup? group;
  final String paymentMethod;
  final bool draftOnly;
  final bool readyForConfirmation;
  final String? note;

  const VoiceSettlementProposal({
    required this.recipientId,
    required this.recipientName,
    required this.amount,
    required this.currency,
    this.verifiedOwedAmount,
    this.group,
    this.paymentMethod = 'UPI',
    this.draftOnly = true,
    this.readyForConfirmation = true,
    this.note,
  });

  factory VoiceSettlementProposal.fromJson(Map<String, dynamic> json) {
    return VoiceSettlementProposal(
      recipientId: (json['recipient_id'] ?? '').toString(),
      recipientName: (json['recipient_name'] ?? 'Member').toString(),
      amount: double.tryParse(json['amount']?.toString() ?? '0') ?? 0.0,
      currency: (json['currency'] ?? 'INR').toString().toUpperCase(),
      verifiedOwedAmount: json['verified_owed_amount'] != null
          ? double.tryParse(json['verified_owed_amount'].toString())
          : null,
      group: json['group'] is Map<String, dynamic>
          ? VoiceDraftGroup.fromJson(json['group'] as Map<String, dynamic>)
          : null,
      paymentMethod: (json['payment_method'] ?? 'UPI').toString(),
      draftOnly: json['draft_only'] as bool? ?? true,
      readyForConfirmation: json['ready_for_confirmation'] as bool? ?? true,
      note: json['note']?.toString(),
    );
  }
}

@immutable
class VoiceQueryResult {
  final String topic;
  final String headline;
  final String summary;
  final String? suggestedRoute;
  final List<String> highlights;

  const VoiceQueryResult({
    required this.topic,
    required this.headline,
    required this.summary,
    this.suggestedRoute,
    this.highlights = const [],
  });

  factory VoiceQueryResult.fromJson(Map<String, dynamic> json) {
    return VoiceQueryResult(
      topic: (json['topic'] ?? 'APP_HELP').toString(),
      headline: (json['headline'] ?? 'EvenBill Assistant').toString(),
      summary: (json['summary'] ?? '').toString(),
      suggestedRoute: json['suggested_route']?.toString(),
      highlights: (json['highlights'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

@immutable
class VoiceTurnResult {
  final String sessionId;
  final String intent;
  final bool draftOnly;
  final bool readyForConfirmation;
  final String? clarificationQuestion;
  final String assistantSpeech;
  final VoiceExpenseDraft draft;
  final VoiceSettlementProposal? settlementProposal;
  final VoiceQueryResult? queryResult;

  const VoiceTurnResult({
    required this.sessionId,
    required this.intent,
    this.draftOnly = true,
    this.readyForConfirmation = false,
    this.clarificationQuestion,
    required this.assistantSpeech,
    required this.draft,
    this.settlementProposal,
    this.queryResult,
  });

  factory VoiceTurnResult.fromJson(Map<String, dynamic> json) {
    final draftMap = json['draft'] is Map<String, dynamic>
        ? json['draft'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return VoiceTurnResult(
      sessionId: (json['session_id'] ?? '').toString(),
      intent: (json['intent'] ?? 'CREATE_OR_UPDATE_EXPENSE').toString(),
      draftOnly: json['draft_only'] as bool? ?? true,
      readyForConfirmation: json['ready_for_confirmation'] as bool? ?? false,
      clarificationQuestion: json['clarification_question']?.toString(),
      assistantSpeech: (json['assistant_speech'] ?? '').toString(),
      draft: VoiceExpenseDraft.fromJson(draftMap),
      settlementProposal: json['settlement_proposal'] is Map<String, dynamic>
          ? VoiceSettlementProposal.fromJson(
              json['settlement_proposal'] as Map<String, dynamic>,
            )
          : null,
      queryResult: json['query_result'] is Map<String, dynamic>
          ? VoiceQueryResult.fromJson(
              json['query_result'] as Map<String, dynamic>,
            )
          : null,
    );
  }
}
