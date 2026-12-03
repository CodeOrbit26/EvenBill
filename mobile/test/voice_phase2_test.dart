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

import 'mocks/mock_repositories.dart';

class _GrantedPermissions implements VoicePermissionService {
  @override
  Future<VoicePermissionResult> checkMicrophonePermission() async =>
      const VoicePermissionResult(isGranted: true);

  @override
  Future<VoicePermissionResult> requestMicrophonePermission() async =>
      const VoicePermissionResult(isGranted: true);

  @override
  Future<bool> openDeviceAppSettings() async => true;
}

class _FakePhase2Transport implements VoiceAudioTransport {
  final StreamController<VoiceTransportEvent> _controller =
      StreamController<VoiceTransportEvent>.broadcast();

  bool _connected = false;
  final List<String> spokenTexts = [];
  int interruptCalls = 0;

  @override
  Stream<VoiceTransportEvent> get events => _controller.stream;

  @override
  bool get isConnected => _connected;

  void emitUserTranscript(String id, String text) {
    _controller.add(
      VoiceTransportTranscriptEvent(
        itemId: id,
        speaker: VoiceSpeaker.user,
        text: text,
        isDelta: false,
        isFinal: true,
      ),
    );
  }

  @override
  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  }) async {
    _connected = true;
    _controller.add(const VoiceTransportConnected(callId: 'rtc_phase2_001'));
  }

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {}

  @override
  Future<void> interruptAssistant() async {
    interruptCalls++;
  }

  @override
  Future<void> speakText(String text) async {
    spokenTexts.add(text);
  }

  @override
  Future<void> commitInputAudio() async {}

  @override
  Future<void> clearInputAudioBuffer() async {}

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    await _controller.close();
  }
}

class _StubPhase2Repository implements VoiceSessionRepository {
  int turnCalls = 0;
  int cancelCalls = 0;
  final List<String> utterances = [];

  @override
  Future<VoiceSessionCredentials> createSession({
    VoiceLanguage preferredLanguage = VoiceLanguage.auto,
    String? clientPlatform,
  }) async {
    return VoiceSessionCredentials(
      sessionId: 'sess-phase2-1',
      provider: 'openai_realtime',
      transport: 'webrtc',
      clientSecret: 'ek_phase2_secret',
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 3)),
      expiresInSeconds: 180,
      webrtcUrl: 'https://api.openai.com/v1/realtime/calls',
      model: 'gpt-realtime',
      dataChannelName: 'oai-events',
      supportedLanguages: const ['en', 'hi', 'hinglish'],
      preferredLanguage: preferredLanguage.apiValue,
      phase1ReadOnly: true,
      privacyNotice: 'Temporary audio only.',
      quota: const VoiceQuotaInfo(
        plan: 'PRO',
        dailyLimit: 50,
        usedToday: 1,
        remainingToday: 49,
      ),
    );
  }

  @override
  Future<void> endSession(String sessionId, {String? callId}) async {}

  @override
  Future<VoiceTurnResult> interpretTurn(
    String sessionId, {
    required String utterance,
    String? timezoneName,
    int? utcOffsetMinutes,
  }) async {
    turnCalls++;
    utterances.add(utterance);

    if (utterance.contains('1200')) {
      return VoiceTurnResult(
        sessionId: sessionId,
        intent: 'CREATE_OR_UPDATE_EXPENSE',
        draftOnly: true,
        readyForConfirmation: false,
        clarificationQuestion: "Multiple people match 'Rahul': Rahul Sharma or Rahul Verma. Which one did you mean?",
        assistantSpeech: "Multiple people match 'Rahul': Rahul Sharma or Rahul Verma. Which one did you mean?",
        draft: const VoiceExpenseDraft(
          draftId: 'draft-1',
          sessionId: 'sess-phase2-1',
          status: VoiceDraftStatus.needsClarification,
          draftOnly: true,
          amount: 1200,
          currency: 'INR',
          description: 'Dinner',
          expenseDate: '2026-11-25',
          group: VoiceDraftGroup(
            groupId: 'grp-1',
            name: 'Goa Trip',
            baseCurrency: 'INR',
          ),
          splitMethod: VoiceSplitMethod.equal,
          payers: [
            VoiceDraftPayer(
              userId: 'u-me',
              name: 'You',
              amountPaid: 1200,
              isCurrentUser: true,
            ),
          ],
          participants: [
            VoiceDraftEntityRef(
              userId: 'u-me',
              name: 'You',
              isCurrentUser: true,
            ),
          ],
          ambiguities: [
            VoiceAmbiguity(
              role: 'participant',
              mention: 'Rahul',
              candidates: [
                VoiceAmbiguityCandidate(
                  id: 'u-r1',
                  displayName: 'Rahul Sharma',
                ),
                VoiceAmbiguityCandidate(id: 'u-r2', displayName: 'Rahul Verma'),
              ],
            ),
          ],
          clarificationQuestion: "Multiple people match 'Rahul': Rahul Sharma or Rahul Verma. Which one did you mean?",
          turnCount: 1,
        ),
      );
    }

    if (utterance == 'Rahul Sharma') {
      return VoiceTurnResult(
        sessionId: sessionId,
        intent: 'CREATE_OR_UPDATE_EXPENSE',
        draftOnly: true,
        readyForConfirmation: true,
        assistantSpeech: 'Draft ready for your review (not saved yet): 1200.00 INR for Dinner.',
        draft: const VoiceExpenseDraft(
          draftId: 'draft-1',
          sessionId: 'sess-phase2-1',
          status: VoiceDraftStatus.readyForReview,
          draftOnly: true,
          amount: 1200,
          currency: 'INR',
          description: 'Dinner',
          expenseDate: '2026-11-25',
          group: VoiceDraftGroup(
            groupId: 'grp-1',
            name: 'Goa Trip',
            baseCurrency: 'INR',
          ),
          splitMethod: VoiceSplitMethod.equal,
          payers: [
            VoiceDraftPayer(
              userId: 'u-me',
              name: 'You',
              amountPaid: 1200,
              isCurrentUser: true,
            ),
          ],
          participants: [
            VoiceDraftEntityRef(
              userId: 'u-me',
              name: 'You',
              isCurrentUser: true,
            ),
            VoiceDraftEntityRef(userId: 'u-r1', name: 'Rahul Sharma'),
          ],
          splits: [
            VoiceDraftSplit(userId: 'u-me', name: 'You', owedAmount: 600),
            VoiceDraftSplit(
              userId: 'u-r1',
              name: 'Rahul Sharma',
              owedAmount: 600,
            ),
          ],
          turnCount: 2,
        ),
      );
    }

    // Correction turn: amount 1500, percentage split 60/40
    return VoiceTurnResult(
      sessionId: sessionId,
      intent: 'CORRECTION',
      draftOnly: true,
      readyForConfirmation: true,
      assistantSpeech: 'Draft ready for your review (not saved yet): 1500.00 INR for Dinner, percentage split.',
      draft: const VoiceExpenseDraft(
        draftId: 'draft-1',
        sessionId: 'sess-phase2-1',
        status: VoiceDraftStatus.readyForReview,
        draftOnly: true,
        amount: 1500,
        currency: 'INR',
        description: 'Dinner',
        expenseDate: '2026-11-25',
        notes: 'Birthday dinner',
        group: VoiceDraftGroup(
          groupId: 'grp-1',
          name: 'Goa Trip',
          baseCurrency: 'INR',
        ),
        splitMethod: VoiceSplitMethod.percentage,
        payers: [
          VoiceDraftPayer(
            userId: 'u-me',
            name: 'You',
            amountPaid: 1500,
            isCurrentUser: true,
          ),
        ],
        participants: [
          VoiceDraftEntityRef(userId: 'u-me', name: 'You', isCurrentUser: true),
          VoiceDraftEntityRef(userId: 'u-r1', name: 'Rahul Sharma'),
        ],
        splits: [
          VoiceDraftSplit(
            userId: 'u-me',
            name: 'You',
            owedAmount: 900,
            percentage: 60,
          ),
          VoiceDraftSplit(
            userId: 'u-r1',
            name: 'Rahul Sharma',
            owedAmount: 600,
            percentage: 40,
          ),
        ],
        turnCount: 3,
      ),
    );
  }

  @override
  Future<VoiceExpenseDraft?> getDraft(String sessionId) async => null;

  @override
  Future<VoiceExpenseDraft> cancelDraft(String sessionId) async {
    cancelCalls++;
    return const VoiceExpenseDraft(
      draftId: 'draft-1',
      sessionId: 'sess-phase2-1',
      status: VoiceDraftStatus.cancelled,
      currency: 'INR',
    );
  }
}

class _StubPhase2Adapter implements HttpClientAdapter {
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  _StubPhase2Adapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  testWidgets(
    'Voice Phase 2 spoken flow: extracts draft, speaks clarification, disambiguates, applies correction, reviews split details, cancels without ledger writes',
    (tester) async {
      final mockExpenseRepo = MockExpenseRepository();
      final initialExpenseCount = mockExpenseRepo.expenses.length;
      final proSub = MockSubscriptionRepository.pro();
      Injection.setMockRepositories(
        expense: mockExpenseRepo,
        subscription: proSub,
      );
      Injection.dataCache.setEntitlement(proSub.currentEntitlement);
      addTearDown(Injection.reset);

      final repo = _StubPhase2Repository();
      final transport = _FakePhase2Transport();
      final perms = _GrantedPermissions();
      final controller = VoiceSessionController(
        repository: repo,
        permissionService: perms,
        transport: transport,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: EvenBillVoiceScreen(onBack: () {}, controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      // Start live voice session
      await tester.tap(find.byKey(const Key('voice_start_button')));
      await tester.pumpAndSettle();

      // 1. Spoken Hinglish phrase transcribed over WebRTC -> clarification spoken + ambiguity chips shown
      transport.emitUserTranscript(
        'u1',
        'Kal Rahul ke saath 1200 ka dinner tha.',
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('voice_expense_draft_card')), findsOneWidget);
      expect(find.text('Draft Only · Not Saved'), findsOneWidget);
      expect(find.text('Dinner'), findsOneWidget);
      expect(find.text('Goa Trip'), findsOneWidget);
      expect(find.text('Rahul Sharma'), findsOneWidget);
      expect(find.text('Rahul Verma'), findsOneWidget);
      expect(
        transport.spokenTexts,
        contains(
          "Multiple people match 'Rahul': Rahul Sharma or Rahul Verma. Which one did you mean?",
        ),
      );

      // 2. User clarifies 'Rahul Sharma' -> Ready to Review with equal split breakdown
      await tester.ensureVisible(find.text('Rahul Sharma'));
      await tester.tap(find.text('Rahul Sharma'));
      await tester.pumpAndSettle();

      expect(find.text('Ready to Review · Not Saved'), findsOneWidget);
      expect(find.textContaining('600.00'), findsWidgets);

      // 3. User supplies correction ('Actually amount 1500 tha, 60/40 percentage split')
      await tester.tap(find.byKey(const Key('voice_toggle_text_input')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('voice_utterance_input')),
        'Actually amount 1500 tha, 60 40 percentage split.',
      );
      await tester.tap(find.byKey(const Key('voice_send_utterance_button')));
      await tester.pumpAndSettle();

      expect(find.textContaining('1,500.00'), findsWidgets);
      expect(find.text('Percentage split'), findsOneWidget);
      expect(find.textContaining('(60%)'), findsOneWidget);
      expect(find.textContaining('(40%)'), findsOneWidget);
      expect(find.text('Note: Birthday dinner'), findsOneWidget);

      // Phase 2 never exposes any 'Save' button or triggers ledger expense creation
      expect(mockExpenseRepo.expenses.length, initialExpenseCount);

      // 4. Cancel Draft clears draft cleanly via backend API
      await tester.ensureVisible(
        find.byKey(const Key('voice_cancel_draft_button')),
      );
      await tester.tap(find.byKey(const Key('voice_cancel_draft_button')));
      await tester.pumpAndSettle();

      expect(repo.cancelCalls, 1);
      expect(find.byKey(const Key('voice_expense_draft_card')), findsNothing);
      expect(
        find.text('Expense draft canceled. Nothing was saved.'),
        findsOneWidget,
      );
      expect(mockExpenseRepo.expenses.length, initialExpenseCount);

      // 5. Ending voice session cancels timers and cleans up cleanly
      await tester.tap(find.byKey(const Key('voice_disconnect_button')));
      await tester.pumpAndSettle();
      expect(find.text('Disconnected'), findsOneWidget);
    },
  );

  test('ApiVoiceSessionRepository interpretTurn and cancelDraft parse structured Phase 2 JSON', () async {
    final requests = <String>[];
    final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/v1'));
    dio.httpClientAdapter = _StubPhase2Adapter((opts) {
      requests.add('${opts.method} ${opts.path}');
      if (opts.path.endsWith('/turns')) {
        return ResponseBody.fromString(
          jsonEncode({
            'data': {
              'session_id': 'sess-99',
              'intent': 'CREATE_OR_UPDATE_EXPENSE',
              'draft_only': true,
              'ready_for_confirmation': true,
              'clarification_question': null,
              'assistant_speech': 'Draft ready for review.',
              'draft': {
                'draft_id': 'd-99',
                'session_id': 'sess-99',
                'status': 'READY_FOR_REVIEW',
                'draft_only': true,
                'amount': '900.00',
                'currency': 'INR',
                'description': 'Coffee',
                'category': 'FOOD',
                'expense_date': '2026-11-26',
                'split_method': 'SHARES',
                'payers': [
                  {
                    'user_id': 'u1',
                    'name': 'You',
                    'amount_paid': '900.00',
                    'is_current_user': true,
                  },
                ],
                'participants': [
                  {'user_id': 'u1', 'name': 'You', 'is_current_user': true},
                  {'user_id': 'u2', 'name': 'Aman'},
                ],
                'splits': [
                  {
                    'user_id': 'u1',
                    'name': 'You',
                    'owed_amount': '600.00',
                    'share_quantity': '2',
                  },
                  {
                    'user_id': 'u2',
                    'name': 'Aman',
                    'owed_amount': '300.00',
                    'share_quantity': '1',
                  },
                ],
              },
            },
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      return ResponseBody.fromString(
        jsonEncode({
          'data': {
            'draft_id': 'd-99',
            'session_id': 'sess-99',
            'status': 'CANCELLED',
            'draft_only': true,
            'currency': 'INR',
          },
        }),
        200,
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
    final apiRepo = ApiVoiceSessionRepository(apiClient: client);

    final turn = await apiRepo.interpretTurn(
      'sess-99',
      utterance: '900 coffee 2 shares me 1 share Aman',
      utcOffsetMinutes: 330,
    );
    expect(turn.readyForConfirmation, isTrue);
    expect(turn.draft.amount, 900.0);
    expect(turn.draft.splitMethod, VoiceSplitMethod.shares);
    expect(turn.draft.splits.first.shareQuantity, 2.0);
    expect(requests.first, 'POST /voice/sessions/sess-99/turns');

    final cancelled = await apiRepo.cancelDraft('sess-99');
    expect(cancelled.status, VoiceDraftStatus.cancelled);
    expect(requests.last, 'POST /voice/sessions/sess-99/draft/cancel');
  });
}
