import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/features/voice/evenbill_voice_screen.dart';
import 'package:evenbill/features/voice/voice_audio_transport.dart';
import 'package:evenbill/features/voice/voice_models.dart';
import 'package:evenbill/features/voice/voice_permission_service.dart';
import 'package:evenbill/features/voice/voice_repository.dart';
import 'package:evenbill/features/voice/voice_session_controller.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';

import 'mocks/mock_repositories.dart';

class _FakePermissionService implements VoicePermissionService {
  VoicePermissionResult nextResult = const VoicePermissionResult(
    isGranted: true,
  );
  int requestCalls = 0;
  int openSettingsCalls = 0;

  @override
  Future<VoicePermissionResult> checkMicrophonePermission() async => nextResult;

  @override
  Future<VoicePermissionResult> requestMicrophonePermission() async {
    requestCalls++;
    return nextResult;
  }

  @override
  Future<bool> openDeviceAppSettings() async {
    openSettingsCalls++;
    return true;
  }
}

class _FakeVoiceRepository implements VoiceSessionRepository {
  int createCalls = 0;
  final List<String> endedSessionIds = [];
  final List<String?> endedCallIds = [];
  VoiceLanguage? lastLanguage;
  Object? errorToThrow;
  Duration sessionTtl = const Duration(minutes: 3);
  VoiceSessionCredentials? lastIssuedSession;

  @override
  Future<VoiceSessionCredentials> createSession({
    VoiceLanguage preferredLanguage = VoiceLanguage.auto,
    String? clientPlatform,
  }) async {
    createCalls++;
    lastLanguage = preferredLanguage;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    final session = VoiceSessionCredentials(
      sessionId: 'voice-sess-$createCalls',
      provider: 'openai_realtime',
      transport: 'webrtc',
      clientSecret: 'ek_test_ephemeral_secret_$createCalls',
      expiresAt: DateTime.now().toUtc().add(sessionTtl),
      expiresInSeconds: sessionTtl.inSeconds,
      webrtcUrl: 'https://api.openai.com/v1/realtime/calls',
      model: 'gpt-realtime',
      dataChannelName: 'oai-events',
      supportedLanguages: const ['en', 'hi', 'hinglish'],
      preferredLanguage: preferredLanguage.apiValue,
      phase1ReadOnly: true,
      privacyNotice: 'Temporary audio processing only.',
      quota: const VoiceQuotaInfo(
        plan: 'FREE',
        dailyLimit: 5,
        usedToday: 1,
        remainingToday: 4,
      ),
    );
    lastIssuedSession = session;
    return session;
  }

  @override
  Future<void> endSession(String sessionId, {String? callId}) async {
    endedSessionIds.add(sessionId);
    endedCallIds.add(callId);
  }

  @override
  Future<VoiceTurnResult> interpretTurn(
    String sessionId, {
    required String utterance,
    String? timezoneName,
    int? utcOffsetMinutes,
  }) async {
    return VoiceTurnResult(
      sessionId: sessionId,
      intent: 'CHITCHAT_OR_QUESTION',
      draftOnly: true,
      readyForConfirmation: false,
      assistantSpeech: '',
      draft: VoiceExpenseDraft(
        draftId: 'draft-noop',
        sessionId: sessionId,
        status: VoiceDraftStatus.empty,
        currency: 'INR',
      ),
    );
  }

  @override
  Future<VoiceExpenseDraft?> getDraft(String sessionId) async => null;

  @override
  Future<VoiceExpenseDraft> cancelDraft(String sessionId) async {
    return VoiceExpenseDraft(
      draftId: 'draft-noop',
      sessionId: sessionId,
      status: VoiceDraftStatus.cancelled,
      currency: 'INR',
    );
  }
}

class _FakeVoiceTransport implements VoiceAudioTransport {
  final StreamController<VoiceTransportEvent> _controller =
      StreamController<VoiceTransportEvent>.broadcast();

  bool _connected = false;
  bool mutedState = false;
  bool speakerState = true;
  int connectCalls = 0;
  int disconnectCalls = 0;
  int disposeCalls = 0;
  int interruptCalls = 0;
  bool failOnConnect = false;
  String callIdToEmit = 'rtc_test_call_001';

  @override
  Stream<VoiceTransportEvent> get events => _controller.stream;

  @override
  bool get isConnected => _connected;

  void emitEvent(VoiceTransportEvent event) {
    if (!_controller.isClosed) {
      _controller.add(event);
    }
  }

  @override
  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  }) async {
    connectCalls++;
    speakerState = speakerOn;
    if (failOnConnect) {
      throw StateError('Simulated WebRTC handshake failure.');
    }
    _connected = true;
    emitEvent(VoiceTransportConnected(callId: callIdToEmit));
  }

  @override
  Future<void> setMuted(bool muted) async {
    mutedState = muted;
  }

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {
    speakerState = enabled;
  }

  @override
  Future<void> interruptAssistant() async {
    interruptCalls++;
  }

  @override
  Future<void> speakText(String text) async {}

  @override
  Future<void> commitInputAudio() async {}

  @override
  Future<void> clearInputAudioBuffer() async {}

  @override
  Future<void> disconnect() async {
    _connected = false;
    disconnectCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await disconnect();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

class _StubDioAdapter implements HttpClientAdapter {
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  _StubDioAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _FakePermissionService fakePerms;
  late _FakeVoiceRepository fakeRepo;
  late _FakeVoiceTransport fakeTransport;

  setUp(() {
    Injection.reset();
    final proSub = MockSubscriptionRepository.pro();
    Injection.setMockRepositories(subscription: proSub);
    Injection.dataCache.setEntitlement(proSub.currentEntitlement);
    fakePerms = _FakePermissionService();
    fakeRepo = _FakeVoiceRepository();
    fakeTransport = _FakeVoiceTransport();
  });

  Widget buildVoiceApp({VoiceSessionController? controller}) {
    return MaterialApp(
      home: EvenBillVoiceScreen(
        onBack: () {},
        controller: controller,
        permissionService: controller == null ? fakePerms : null,
        repository: controller == null ? fakeRepo : null,
        transport: controller == null ? fakeTransport : null,
      ),
    );
  }

  testWidgets('Does not start recording automatically when opened', (
    tester,
  ) async {
    await tester.pumpWidget(buildVoiceApp());
    await tester.pumpAndSettle();

    expect(find.text('EvenBill Voice'), findsOneWidget);
    expect(find.text('Ready'), findsOneWidget);
    expect(find.byKey(const Key('voice_start_button')), findsOneWidget);
    expect(fakePerms.requestCalls, 0);
    expect(fakeRepo.createCalls, 0);
    expect(fakeTransport.connectCalls, 0);
  });

  testWidgets('Handles temporary and permanent microphone permission denial', (
    tester,
  ) async {
    fakePerms.nextResult = const VoicePermissionResult(
      isGranted: false,
      isPermanentlyDenied: false,
    );

    await tester.pumpWidget(buildVoiceApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('voice_start_button')));
    await tester.pumpAndSettle();

    expect(find.text('Mic Denied'), findsOneWidget);
    expect(find.text('Microphone Permission Needed'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);
    expect(fakeRepo.createCalls, 0);

    // Permanent denial shows Open Settings CTA
    fakePerms.nextResult = const VoicePermissionResult(
      isGranted: false,
      isPermanentlyDenied: true,
    );
    await tester.tap(find.text('Try Again'));
    await tester.pumpAndSettle();

    expect(find.text('Open Settings'), findsOneWidget);
    await tester.tap(find.text('Open Settings'));
    await tester.pump();
    expect(fakePerms.openSettingsCalls, 1);

    // Granting permission recovers cleanly
    fakePerms.nextResult = const VoicePermissionResult(isGranted: true);
    await tester.tap(find.text('Try Again'));
    await tester.pumpAndSettle();

    expect(fakeRepo.createCalls, 1);
    expect(fakeTransport.connectCalls, 1);
    expect(find.text('Listening'), findsOneWidget);
  });

  testWidgets(
    'Renders live Hindi/English/Hinglish transcripts, speaking/mute controls, and clears temporary secret',
    (tester) async {
      await tester.pumpWidget(buildVoiceApp());
      await tester.pumpAndSettle();

      // Select Hinglish before connecting
      await tester.tap(find.text('Hinglish'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('voice_start_button')));
      await tester.pumpAndSettle();

      expect(fakeRepo.lastLanguage, VoiceLanguage.hinglish);
      expect(fakeRepo.lastIssuedSession?.hasSecret, isFalse);
      expect(find.text('Listening'), findsOneWidget);

      // Emit user speaking + Hinglish transcript + assistant Hindi/English reply
      fakeTransport.emitEvent(
        const VoiceTransportSpeechActivity(
          userSpeaking: true,
          assistantSpeaking: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Hearing your voice...'), findsOneWidget);

      fakeTransport.emitEvent(
        const VoiceTransportTranscriptEvent(
          itemId: 'user_1',
          speaker: VoiceSpeaker.user,
          text: 'Arre bhai, bill split kaise work karta hai?',
          isDelta: false,
          isFinal: true,
        ),
      );
      fakeTransport.emitEvent(
        const VoiceTransportSpeechActivity(
          userSpeaking: false,
          assistantSpeaking: true,
        ),
      );
      fakeTransport.emitEvent(
        const VoiceTransportTranscriptEvent(
          itemId: 'asst_1',
          speaker: VoiceSpeaker.assistant,
          text: 'Main Hinglish aur हिन्दी ',
          isDelta: true,
          isFinal: false,
        ),
      );
      fakeTransport.emitEvent(
        const VoiceTransportTranscriptEvent(
          itemId: 'asst_1',
          speaker: VoiceSpeaker.assistant,
          text: 'dono mein samjha sakta hoon.',
          isDelta: true,
          isFinal: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Assistant Speaking'), findsOneWidget);
      expect(
        find.text('Arre bhai, bill split kaise work karta hai?'),
        findsOneWidget,
      );
      expect(
        find.text('Main Hinglish aur हिन्दी dono mein samjha sakta hoon.'),
        findsOneWidget,
      );

      // Interrupt assistant reply
      await tester.ensureVisible(
        find.byKey(const Key('voice_interrupt_button')),
      );
      await tester.tap(find.byKey(const Key('voice_interrupt_button')));
      await tester.pumpAndSettle();
      expect(fakeTransport.interruptCalls, 1);

      // Mute and unmute mic
      await tester.ensureVisible(find.byKey(const Key('voice_mute_button')));
      await tester.tap(find.byKey(const Key('voice_mute_button')));
      await tester.pumpAndSettle();
      expect(fakeTransport.mutedState, isTrue);
      expect(find.text('Muted'), findsOneWidget);
      expect(find.text('Unmute'), findsOneWidget);

      await tester.tap(find.byKey(const Key('voice_mute_button')));
      await tester.pumpAndSettle();
      expect(fakeTransport.mutedState, isFalse);
      expect(find.text('Mute'), findsOneWidget);

      // Speaker / Earpiece toggle
      await tester.tap(find.byKey(const Key('voice_speaker_button')));
      await tester.pumpAndSettle();
      expect(fakeTransport.speakerState, isFalse);
      expect(find.text('Earpiece'), findsWidgets);

      // Disconnect ends backend session and clears temporary transcripts
      await tester.tap(find.byKey(const Key('voice_disconnect_button')));
      await tester.pumpAndSettle();

      expect(find.text('Disconnected'), findsOneWidget);
      expect(fakeRepo.endedSessionIds, contains('voice-sess-1'));
      expect(fakeRepo.endedCallIds, contains('rtc_test_call_001'));
      expect(
        find.text('Arre bhai, bill split kaise work karta hai?'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Handles network interruption, retry, and full disposal cleanup',
    (tester) async {
      await tester.pumpWidget(buildVoiceApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('voice_start_button')));
      await tester.pumpAndSettle();
      expect(find.text('Listening'), findsOneWidget);

      // Simulate WebRTC network interruption
      fakeTransport.emitEvent(
        const VoiceTransportError(
          'Voice connection lost due to a network interruption.',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connection Error'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      // Retry reconnects cleanly
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(fakeRepo.createCalls, 2);
      expect(find.text('Listening'), findsOneWidget);

      // Unmounting disposes transport & cancels timers cleanly
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(fakeTransport.disposeCalls, 1);
      expect(fakeRepo.endedSessionIds, contains('voice-sess-2'));
    },
  );

  testWidgets(
    'App lifecycle background interruption immediately ends recording session',
    (tester) async {
      final controller = VoiceSessionController(
        repository: fakeRepo,
        permissionService: fakePerms,
        transport: fakeTransport,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(buildVoiceApp(controller: controller));
      await tester.pumpAndSettle();

      // Pausing while idle stays idle without connecting
      await controller.handleAppLifecycleState(AppLifecycleState.paused);
      expect(controller.state, VoiceConnectionState.idle);

      // Connect then simulate backgrounding
      await controller.startSession();
      await tester.pumpAndSettle();
      expect(controller.isSessionActive, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();

      expect(controller.isSessionActive, isFalse);
      expect(controller.state, VoiceConnectionState.disconnected);
      expect(fakeTransport.disconnectCalls, greaterThanOrEqualTo(1));
      expect(fakeRepo.endedSessionIds, contains('voice-sess-1'));
    },
  );

  testWidgets('Overview AppBar exposes isolated EvenBill Voice entry point', (
    tester,
  ) async {
    final proSub = MockSubscriptionRepository.pro();
    Injection.setMockRepositories(
      auth: MockAuthRepository(),
      group: MockGroupRepository(),
      expense: MockExpenseRepository(),
      settlement: MockSettlementRepository(),
      friend: MockFriendRepository(),
      activity: MockActivityRepository(),
      subscription: proSub,
      pro: MockProRepository(),
    );
    Injection.dataCache.setEntitlement(proSub.currentEntitlement);
    addTearDown(Injection.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: AppNavigationShell(
          currentThemeMode: ThemeMode.light,
          onThemeChanged: (_) {},
          onSignOut: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final voiceButton = find.byTooltip('EvenBill Voice');
    expect(voiceButton, findsOneWidget);
    await tester.tap(voiceButton);
    await tester.pumpAndSettle();

    expect(find.text('EvenBill Voice'), findsOneWidget);
    expect(find.byKey(const Key('voice_start_button')), findsOneWidget);
  });

  test('Transport GA URL omits ?model= query parameter and redacts leaked tokens in errors', () {
    expect(
      FlutterWebRtcVoiceTransport.buildCallsEndpointUrl(
        'https://api.openai.com/v1/realtime/calls',
      ),
      'https://api.openai.com/v1/realtime/calls',
    );
    expect(
      FlutterWebRtcVoiceTransport.sanitizeProviderErrorMessage(
        'Error using Bearer myjwt_abc123 ek_secret_token_999 and sk-live-secret-123456',
      ),
      'Error using Bearer [REDACTED] [REDACTED] and [REDACTED]',
    );
  });

  test('VoiceTransportError immediately cleans up transport and ends active backend session', () async {
    final controller = VoiceSessionController(
      repository: fakeRepo,
      permissionService: fakePerms,
      transport: fakeTransport,
    );
    addTearDown(controller.dispose);

    await controller.startSession();
    expect(controller.state, VoiceConnectionState.listening);

    final disconnectsBefore = fakeTransport.disconnectCalls;
    fakeTransport.emitEvent(
      const VoiceTransportError(
        'Voice connection lost due to a network interruption.',
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(controller.state, VoiceConnectionState.error);
    expect(controller.activeSession, isNull);
    expect(fakeTransport.disconnectCalls, disconnectsBefore + 1);
    expect(fakeRepo.endedSessionIds, contains('voice-sess-1'));
  });

  test('Connect failure after createSession cleans up backend session instead of leaking ACTIVE state', () async {
    fakeTransport.failOnConnect = true;
    final controller = VoiceSessionController(
      repository: fakeRepo,
      permissionService: fakePerms,
      transport: fakeTransport,
    );
    addTearDown(controller.dispose);

    await controller.startSession();

    expect(controller.state, VoiceConnectionState.error);
    expect(controller.activeSession, isNull);
    expect(fakeRepo.createCalls, 1);
    expect(fakeRepo.endedSessionIds, contains('voice-sess-1'));
  });

  test('Structured 403 FEATURE_LOCKED error unwraps readable quota message instead of raw Map string', () async {
    final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/v1'));
    dio.httpClientAdapter = _StubDioAdapter((_) {
      return ResponseBody.fromString(
        jsonEncode({
          'detail': {
            'code': 'FEATURE_LOCKED',
            'feature_key': 'VOICE_ASSISTANT',
            'detail': 'You have reached your daily limit of 5 voice sessions on the FREE plan.',
            'plan': 'FREE',
          },
        }),
        403,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final client = ApiClient(
      customDio: dio,
      customTokenStorage: InMemoryTokenStorage()
        ..saveTokens(accessToken: 'jwt', refreshToken: 'ref'),
    );
    final repo = ApiVoiceSessionRepository(apiClient: client);

    await expectLater(
      repo.createSession(preferredLanguage: VoiceLanguage.auto),
      throwsA(
        isA<ApiException>()
            .having((e) => e.isForbidden, 'isForbidden', isTrue)
            .having(
              (e) => e.message,
              'message',
              'You have reached your daily limit of 5 voice sessions on the FREE plan.',
            ),
      ),
    );
  });
}
