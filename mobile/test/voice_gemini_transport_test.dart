import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/features/voice/voice_audio_transport.dart';
import 'package:evenbill/features/voice/voice_models.dart';
import 'package:evenbill/features/voice/voice_permission_service.dart';
import 'package:evenbill/features/voice/voice_repository.dart';
import 'package:evenbill/features/voice/voice_session_controller.dart';

class _FakePcmAudioBridge implements VoicePcmAudioBridge {
  final StreamController<Uint8List> _micController =
      StreamController<Uint8List>.broadcast();

  bool started = false;
  bool muted = false;
  bool speakerOn = true;
  int flushCalls = 0;
  int stopCalls = 0;
  final List<Uint8List> playedChunks = [];

  @override
  Stream<Uint8List> get inputAudioStream => _micController.stream;

  void emitMicPcm(Uint8List bytes) {
    _micController.add(bytes);
  }

  @override
  Future<void> start({
    int inputSampleRate = 16000,
    int outputSampleRate = 24000,
    bool speakerOn = true,
  }) async {
    started = true;
    this.speakerOn = speakerOn;
  }

  @override
  Future<void> writeAudio(Uint8List pcmBytes) async {
    playedChunks.add(pcmBytes);
  }

  @override
  Future<void> flushOutput() async {
    flushCalls++;
  }

  @override
  Future<void> setMuted(bool muted) async {
    this.muted = muted;
  }

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {
    speakerOn = enabled;
  }

  @override
  Future<void> stop() async {
    started = false;
    stopCalls++;
  }
}

class _FakeVoiceWebSocketChannel implements VoiceWebSocketChannel {
  final StreamController<dynamic> incoming = StreamController<dynamic>();
  final List<Map<String, dynamic>> sentMessages = [];
  bool closed = false;

  @override
  Stream<dynamic> get stream => incoming.stream;

  @override
  void sendText(String text) {
    sentMessages.add(jsonDecode(text) as Map<String, dynamic>);
  }

  void pushServerJson(Map<String, dynamic> payload) {
    incoming.add(jsonEncode(payload));
  }

  @override
  Future<void> close() async {
    closed = true;
    await incoming.close();
  }
}

class _FakeVoiceRepo implements VoiceSessionRepository {
  final List<String> endedIds = [];
  final List<String> utterances = [];

  @override
  Future<VoiceSessionCredentials> createSession({
    VoiceLanguage preferredLanguage = VoiceLanguage.auto,
    String? clientPlatform,
  }) async {
    return VoiceSessionCredentials.fromJson({
      'session_id': 'gem-sess-101',
      'provider': 'gemini_live',
      'transport': 'backend_ws',
      'client_secret': 'eb_ws_ephemeral_ticket_abc',
      'stream_url': '/api/v1/voice/sessions/gem-sess-101/stream',
      'webrtc_url': null,
      'model': 'gemini-2.5-flash-native-audio-preview-12-2025',
      'voice': 'Aoede',
      'expires_at': DateTime.now()
          .toUtc()
          .add(const Duration(minutes: 3))
          .toIso8601String(),
      'expires_in_seconds': 180,
      'quota': {
        'plan': 'PRO',
        'daily_limit': 50,
        'used_today': 1,
        'remaining_today': 49,
      },
    });
  }

  @override
  Future<void> endSession(String sessionId, {String? callId}) async {
    endedIds.add(sessionId);
  }

  @override
  Future<VoiceTurnResult> interpretTurn(
    String sessionId, {
    required String utterance,
    String? timezoneName,
    int? utcOffsetMinutes,
  }) async {
    utterances.add(utterance);
    return VoiceTurnResult.fromJson({
      'session_id': sessionId,
      'intent': 'CREATE_OR_UPDATE_EXPENSE',
      'assistant_speech': 'Got ₹500 for Lunch. Which group is this for?',
      'draft': {
        'draft_id': 'draft-gem-1',
        'session_id': sessionId,
        'status': 'NEEDS_CLARIFICATION',
        'amount': '500.00',
        'currency': 'INR',
        'description': 'Lunch',
        'split_method': 'EQUAL',
        'participants_mode': 'EXPLICIT',
        'missing_fields': ['group'],
        'clarification_prompt': 'Got ₹500 for Lunch. Which group is this for?',
        'turn_count': 1,
        'ready_for_review': false,
      },
    });
  }

  @override
  Future<VoiceExpenseDraft> cancelDraft(String sessionId) async =>
      VoiceExpenseDraft(
        draftId: 'draft-gem-1',
        sessionId: sessionId,
        status: VoiceDraftStatus.cancelled,
        currency: 'INR',
      );

  @override
  Future<VoiceExpenseDraft?> getDraft(String sessionId) async => null;
}

class _GrantedPerms implements VoicePermissionService {
  @override
  Future<VoicePermissionResult> checkMicrophonePermission() async =>
      const VoicePermissionResult(isGranted: true);

  @override
  Future<VoicePermissionResult> requestMicrophonePermission() async =>
      const VoicePermissionResult(isGranted: true);

  @override
  Future<bool> openDeviceAppSettings() async => true;
}

void main() {
  test('VoiceSessionCredentials parses Gemini backend_ws payload without OpenAI defaults', () {
    final creds = VoiceSessionCredentials.fromJson({
      'session_id': 's-1',
      'provider': 'gemini_live',
      'transport': 'backend_ws',
      'client_secret': 'eb_ws_token_xyz',
      'stream_url': '/api/v1/voice/sessions/s-1/stream',
      'webrtc_url': null,
      'model': 'gemini-2.5-flash-native-audio-preview-12-2025',
      'voice': 'Aoede',
      'expires_in_seconds': 180,
      'quota': {'plan': 'PRO', 'daily_limit': 50, 'used_today': 2, 'remaining_today': 48},
    });

    expect(creds.provider, 'gemini_live');
    expect(creds.transport, 'backend_ws');
    expect(creds.streamUrl, '/api/v1/voice/sessions/s-1/stream');
    expect(creds.voice, 'Aoede');
    expect(creds.webrtcUrl, '');
  });

  test('BackendWebSocketVoiceTransport resolves production wss and local ws URLs cleanly', () {
    final creds = VoiceSessionCredentials.fromJson({
      'session_id': 's-2',
      'provider': 'gemini_live',
      'transport': 'backend_ws',
      'client_secret': 'eb_ws_123',
      'stream_url': '/api/v1/voice/sessions/s-2/stream',
    });

    expect(
      BackendWebSocketVoiceTransport.buildWebSocketUri(
        creds,
        apiBaseUrl: 'https://evenbill-api.onrender.com/api/v1',
      ).toString(),
      'wss://evenbill-api.onrender.com/api/v1/voice/sessions/s-2/stream',
    );
    expect(
      BackendWebSocketVoiceTransport.buildWebSocketUri(
        creds,
        apiBaseUrl: 'http://10.0.2.2:8000/api/v1',
      ).toString(),
      'ws://10.0.2.2:8000/api/v1/voice/sessions/s-2/stream',
    );
  });

  test('BackendWebSocketVoiceTransport streams PCM, clears secret, plays audio, and drives VoiceSessionController', () async {
    final bridge = _FakePcmAudioBridge();
    late _FakeVoiceWebSocketChannel fakeWs;
    Uri? capturedUri;
    Map<String, dynamic>? capturedHeaders;

    final wsTransport = BackendWebSocketVoiceTransport(
      pcmBridge: bridge,
      accessTokenProvider: () async => 'jwt_user_token_123',
      apiBaseUrlProvider: () => 'https://evenbill-api.onrender.com/api/v1',
      wsConnector: (uri, {headers}) async {
        capturedUri = uri;
        capturedHeaders = headers;
        fakeWs = _FakeVoiceWebSocketChannel();
        scheduleMicrotask(() {
          fakeWs.pushServerJson({
            'type': 'session_ready',
            'session_id': 'gem-sess-101',
            'provider': 'gemini_live',
            'output_sample_rate': 24000,
          });
        });
        return fakeWs;
      },
    );

    final adaptive = AdaptiveVoiceAudioTransport(wsTransport: wsTransport);
    final repo = _FakeVoiceRepo();
    final controller = VoiceSessionController(
      repository: repo,
      permissionService: _GrantedPerms(),
      transport: adaptive,
    );
    addTearDown(controller.dispose);

    await controller.startSession();
    expect(controller.state, VoiceConnectionState.listening);
    expect(capturedUri.toString(), 'wss://evenbill-api.onrender.com/api/v1/voice/sessions/gem-sess-101/stream');
    expect(capturedHeaders?['Authorization'], 'Bearer jwt_user_token_123');
    expect(capturedHeaders?['X-Voice-Session-Token'], 'eb_ws_ephemeral_ticket_abc');
    expect(controller.activeSession?.hasSecret, isFalse);
    expect(bridge.started, isTrue);

    // Emit mic PCM frame while unmuted -> uploaded over WS; muted -> suppressed
    bridge.emitMicPcm(Uint8List.fromList([0, 16, 0, 16, 0, 16, 0, 16]));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fakeWs.sentMessages.any((m) => m['type'] == 'audio_chunk'), isTrue);

    await controller.toggleMute();
    final beforeMuteCount = fakeWs.sentMessages.length;
    bridge.emitMicPcm(Uint8List.fromList([0, 32, 0, 32]));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fakeWs.sentMessages.length, beforeMuteCount);

    // Finalized user transcript -> triggers Phase 2 turn -> speaks reply via WS
    fakeWs.pushServerJson({
      'type': 'input_transcript',
      'item_id': 'user_gem_1',
      'text': 'Lunch 500',
      'is_delta': false,
      'is_final': true,
    });
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(repo.utterances, ['Lunch 500']);
    expect(controller.activeDraft?.amount, 500.0);
    expect(
      fakeWs.sentMessages.any(
        (m) => m['type'] == 'speak_text' && (m['text'] as String).contains('Lunch'),
      ),
      isTrue,
    );

    // Incoming 24kHz PCM audio plays natively; interruption flushes AudioTrack
    final outPcm = Uint8List.fromList([1, 2, 3, 4, 5, 6]);
    fakeWs.pushServerJson({
      'type': 'audio_delta',
      'mime_type': 'audio/pcm;rate=24000',
      'data': base64Encode(outPcm),
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(bridge.playedChunks, [outPcm]);

    fakeWs.pushServerJson({'type': 'response_interrupted'});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(bridge.flushCalls, greaterThanOrEqualTo(1));

    await controller.disconnect();
    expect(repo.endedIds, ['gem-sess-101']);
    expect(bridge.stopCalls, greaterThanOrEqualTo(1));
  });

  test('BackendWebSocketVoiceTransport maps upstream errors with redaction and disconnect reason', () async {
    final bridge = _FakePcmAudioBridge();
    late _FakeVoiceWebSocketChannel fakeWs;
    final transport = BackendWebSocketVoiceTransport(
      pcmBridge: bridge,
      accessTokenProvider: () async => 'jwt_user_token_123',
      apiBaseUrlProvider: () => 'https://evenbill-api.onrender.com/api/v1',
      wsConnector: (uri, {headers}) async {
        fakeWs = _FakeVoiceWebSocketChannel();
        fakeWs.pushServerJson({'type': 'session_ready'});
        return fakeWs;
      },
    );
    addTearDown(transport.dispose);

    final events = <VoiceTransportEvent>[];
    final sub = transport.events.listen(events.add);
    addTearDown(sub.cancel);

    final creds = VoiceSessionCredentials.fromJson({
      'session_id': 'gem-err-1',
      'provider': 'gemini_live',
      'transport': 'backend_ws',
      'client_secret': 'eb_ws_secret_999',
      'stream_url': '/api/v1/voice/sessions/gem-err-1/stream',
    });

    await transport.connect(creds);
    expect(transport.isConnected, isTrue);

    fakeWs.pushServerJson({
      'type': 'error',
      'message': 'Upstream failed for AIzaSyLeakedTestKey1234567890ABCD and eb_ws_secret_999',
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final err = events.whereType<VoiceTransportError>().single;
    expect(err.message, isNot(contains('AIzaSyLeakedTestKey')));
    expect(err.message, isNot(contains('eb_ws_secret_999')));

    fakeWs.pushServerJson({'type': 'session_ended', 'reason': 'expired'});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(transport.isConnected, isFalse);
    expect(
      events.whereType<VoiceTransportDisconnected>().single.reason,
      'expired',
    );
  });
}
