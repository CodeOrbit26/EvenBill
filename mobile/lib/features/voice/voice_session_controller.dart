import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'voice_audio_transport.dart';
import 'voice_models.dart';
import 'voice_permission_service.dart';
import 'voice_repository.dart';

class VoiceSessionController extends ChangeNotifier {
  final VoiceSessionRepository _repository;
  final VoicePermissionService _permissionService;
  final VoiceAudioTransport _transport;
  final String _clientPlatform;

  StreamSubscription<VoiceTransportEvent>? _transportSubscription;
  Timer? _expiryTimer;

  VoiceConnectionState _state = VoiceConnectionState.idle;
  VoiceLanguage _selectedLanguage = VoiceLanguage.auto;
  bool _isMuted = false;
  bool _isSpeakerOn = true;
  bool _isPermissionPermanentlyDenied = false;
  bool _userSpeaking = false;
  bool _assistantSpeaking = false;
  double _inputLevel = 0.0;
  List<double> _waveformBars = List<double>.filled(24, 0.08);
  final List<VoiceTranscriptEntry> _transcripts = <VoiceTranscriptEntry>[];
  VoiceSessionCredentials? _activeSession;
  String? _activeCallId;
  VoiceExpenseDraft? _activeDraft;
  String? _draftSessionId;
  VoiceSettlementProposal? _activeSettlementProposal;
  VoiceQueryResult? _activeQueryResult;
  bool _isInterpretingTurn = false;
  bool _isHoldingToTalk = false;
  Future<void> _turnQueue = Future<void>.value();
  String? _statusNote;
  String? _errorMessage;
  bool _isDisposed = false;
  int _connectGeneration = 0;

  VoiceSessionController({
    required VoiceSessionRepository repository,
    required VoicePermissionService permissionService,
    required VoiceAudioTransport transport,
    String clientPlatform = 'android',
  }) : _repository = repository,
       _permissionService = permissionService,
       _transport = transport,
       _clientPlatform = clientPlatform {
    _transportSubscription = _transport.events.listen(_onTransportEvent);
  }

  VoiceConnectionState get state => _state;
  VoiceLanguage get selectedLanguage => _selectedLanguage;
  bool get isMuted => _isMuted;
  bool get isSpeakerOn => _isSpeakerOn;
  bool get isPermissionPermanentlyDenied => _isPermissionPermanentlyDenied;
  bool get userSpeaking => _userSpeaking;
  bool get assistantSpeaking => _assistantSpeaking;
  double get inputLevel => _inputLevel;
  List<double> get waveformBars => List<double>.unmodifiable(_waveformBars);
  List<VoiceTranscriptEntry> get transcripts =>
      List<VoiceTranscriptEntry>.unmodifiable(_transcripts);
  VoiceSessionCredentials? get activeSession => _activeSession;
  VoiceExpenseDraft? get activeDraft => _activeDraft;
  VoiceSettlementProposal? get activeSettlementProposal =>
      _activeSettlementProposal;
  VoiceQueryResult? get activeQueryResult => _activeQueryResult;
  bool get isInterpretingTurn => _isInterpretingTurn;
  bool get isHoldingToTalk => _isHoldingToTalk;
  String? get statusNote => _statusNote;
  String? get errorMessage => _errorMessage;

  bool get isSessionActive =>
      _state == VoiceConnectionState.creatingSession ||
      _state == VoiceConnectionState.connecting ||
      _state == VoiceConnectionState.connected ||
      _state == VoiceConnectionState.listening ||
      _state == VoiceConnectionState.speaking;

  bool get canChangeLanguage => !isSessionActive;

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  void setLanguage(VoiceLanguage language) {
    if (!canChangeLanguage || _selectedLanguage == language) return;
    _selectedLanguage = language;
    _safeNotify();
  }

  Future<void> startSession() async {
    if (_state == VoiceConnectionState.checkingPermission ||
        _state == VoiceConnectionState.creatingSession ||
        _state == VoiceConnectionState.connecting) {
      return;
    }

    final int opGen = ++_connectGeneration;
    _errorMessage = null;
    _statusNote = null;
    _activeDraft = null;
    _draftSessionId = null;
    _isInterpretingTurn = false;
    _isPermissionPermanentlyDenied = false;
    _state = VoiceConnectionState.checkingPermission;
    _safeNotify();

    try {
      final perm = await _permissionService.requestMicrophonePermission();
      if (_isDisposed || opGen != _connectGeneration) return;

      if (!perm.isGranted) {
        _isPermissionPermanentlyDenied = perm.isPermanentlyDenied;
        _state = VoiceConnectionState.permissionDenied;
        _errorMessage = perm.isPermanentlyDenied
            ? 'Microphone permission was permanently denied. Enable it in App Settings to use EvenBill Voice.'
            : 'Microphone permission is required to talk with EvenBill Voice.';
        _safeNotify();
        return;
      }

      _state = VoiceConnectionState.creatingSession;
      _safeNotify();

      final session = await _repository.createSession(
        preferredLanguage: _selectedLanguage,
        clientPlatform: _clientPlatform,
      );
      if (_isDisposed || opGen != _connectGeneration) {
        session.clearSecret();
        await _safeEndBackendSession(session.sessionId);
        return;
      }

      _activeSession = session;
      _state = VoiceConnectionState.connecting;
      _safeNotify();

      await _transport.connect(session, speakerOn: _isSpeakerOn);
      session.clearSecret();

      if (_isDisposed || opGen != _connectGeneration) {
        await _transport.disconnect();
        await _safeEndBackendSession(session.sessionId, callId: _activeCallId);
        return;
      }

      _startExpiryWatchdog(session);
      _isMuted = false;
      _state = VoiceConnectionState.listening;
      _safeNotify();
    } catch (e) {
      final failedSession = _activeSession;
      final failedCallId = _activeCallId;
      _activeSession?.clearSecret();
      _activeSession = null;
      _activeCallId = null;
      await _cleanupTransportOnly();
      if (failedSession != null && failedSession.sessionId.isNotEmpty) {
        unawaited(
          _safeEndBackendSession(failedSession.sessionId, callId: failedCallId),
        );
      }
      if (_isDisposed || opGen != _connectGeneration) return;
      _state = VoiceConnectionState.error;
      _errorMessage = e.toString().replaceFirst('Bad state: ', '');
      _safeNotify();
    }
  }

  Future<void> beginHoldToTalk() async {
    if (_isDisposed) return;
    _isHoldingToTalk = true;
    _errorMessage = null;
    _statusNote = null;

    if (!isSessionActive) {
      _safeNotify();
      await startSession();
      if (_isDisposed) return;
      if (!_isHoldingToTalk && isSessionActive) {
        // User released before initial WebRTC connect completed: mute safely without processing
        _isMuted = true;
        _userSpeaking = false;
        await _transport.setMuted(true);
        _updateLevel(0.0);
        _statusNote = 'Hold the mic button while speaking, then release.';
        _syncLiveState();
        _safeNotify();
      }
      return;
    }

    if (_assistantSpeaking) {
      await interruptAssistant();
    }
    await _transport.clearInputAudioBuffer();
    if (_isMuted) {
      _isMuted = false;
      await _transport.setMuted(false);
    }
    _syncLiveState();
    _safeNotify();
  }

  Future<void> endHoldToTalk() async {
    if (_isDisposed) return;
    final wasHolding = _isHoldingToTalk;
    _isHoldingToTalk = false;
    if (!wasHolding || !isSessionActive) {
      _safeNotify();
      return;
    }

    // Brief tail to capture final syllable before muting & committing
    await Future<void>.delayed(const Duration(milliseconds: 160));
    if (_isDisposed) return;

    if (isSessionActive && !_isMuted) {
      _isMuted = true;
      _userSpeaking = false;
      await _transport.setMuted(true);
      await _transport.commitInputAudio();
      _updateLevel(0.0);
      _syncLiveState();
    }
    _safeNotify();
  }

  Future<void> cancelHoldToTalk() async {
    if (_isDisposed) return;
    _isHoldingToTalk = false;
    if (_state == VoiceConnectionState.checkingPermission ||
        _state == VoiceConnectionState.creatingSession ||
        _state == VoiceConnectionState.connecting) {
      await disconnect(statusMessage: 'Voice capture canceled.');
      return;
    }
    if (isSessionActive) {
      _isMuted = true;
      _userSpeaking = false;
      await _transport.setMuted(true);
      await _transport.clearInputAudioBuffer();
      _updateLevel(0.0);
      _statusNote = 'Voice capture canceled.';
      _syncLiveState();
    }
    _safeNotify();
  }

  Future<void> retry() => startSession();

  Future<void> openAppSettings() => _permissionService.openDeviceAppSettings();

  Future<void> toggleMute() async {
    if (!isSessionActive) return;
    final nextMuted = !_isMuted;
    _isMuted = nextMuted;
    await _transport.setMuted(nextMuted);
    if (nextMuted) {
      _userSpeaking = false;
      _updateLevel(0.0);
    }
    _syncLiveState();
    _safeNotify();
  }

  Future<void> toggleSpeakerphone() async {
    _isSpeakerOn = !_isSpeakerOn;
    if (_transport.isConnected) {
      await _transport.setSpeakerphoneEnabled(_isSpeakerOn);
    }
    _safeNotify();
  }

  Future<void> interruptAssistant() async {
    if (!_assistantSpeaking) return;
    await _transport.interruptAssistant();
    _assistantSpeaking = false;
    _syncLiveState();
    _safeNotify();
  }

  Future<void> disconnect({
    String? statusMessage,
    bool clearTranscriptBuffers = false,
  }) async {
    _connectGeneration++;
    _cancelExpiryTimer();

    final sessionId = _activeSession?.sessionId;
    final callId = _activeCallId;
    _activeSession?.clearSecret();

    await _cleanupTransportOnly();

    if (sessionId != null && sessionId.isNotEmpty) {
      unawaited(_safeEndBackendSession(sessionId, callId: callId));
    }

    _activeSession = null;
    _activeCallId = null;
    _isHoldingToTalk = false;
    _isMuted = false;
    _userSpeaking = false;
    _assistantSpeaking = false;
    _inputLevel = 0.0;
    _waveformBars = List<double>.filled(24, 0.08);
    if (clearTranscriptBuffers) {
      _transcripts.clear();
      _activeDraft = null;
      _draftSessionId = null;
      _activeSettlementProposal = null;
      _activeQueryResult = null;
    }
    _isInterpretingTurn = false;
    _errorMessage = null;
    _statusNote = statusMessage;
    _state = VoiceConnectionState.disconnected;
    _safeNotify();
  }

  Future<void> submitUtterance(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _isDisposed) return;
    if (_activeSession == null) {
      _statusNote = 'Tap Start Voice first so I can review that expense.';
      _safeNotify();
      return;
    }
    await _enqueueTurnInterpretation(trimmed, appendUserBubble: true);
  }

  Future<void> cancelDraft() async {
    if (_isDisposed) return;
    if (_assistantSpeaking) {
      try {
        await _transport.interruptAssistant();
      } catch (_) {}
      _assistantSpeaking = false;
    }
    final sid = _activeSession?.sessionId ?? _draftSessionId;
    _activeDraft = null;
    _draftSessionId = null;
    _activeSettlementProposal = null;
    _activeQueryResult = null;
    _statusNote = 'Expense draft canceled. Nothing was saved.';
    _safeNotify();
    if (sid != null && sid.isNotEmpty) {
      try {
        await _repository.cancelDraft(sid);
      } catch (_) {}
    }
  }

  Future<void> _enqueueTurnInterpretation(
    String utterance, {
    required bool appendUserBubble,
  }) {
    _turnQueue = _turnQueue
        .catchError((_) {})
        .then(
          (_) => _interpretTurnInternal(
            utterance,
            appendUserBubble: appendUserBubble,
          ),
        );
    return _turnQueue;
  }

  Future<void> _interpretTurnInternal(
    String utterance, {
    required bool appendUserBubble,
  }) async {
    final sessionId = _activeSession?.sessionId;
    if (_isDisposed || sessionId == null || sessionId.isEmpty) return;

    final trimmed = utterance.trim();
    if (trimmed.isEmpty) return;

    if (appendUserBubble) {
      _upsertTranscript(
        VoiceTransportTranscriptEvent(
          itemId: 'user_input_${DateTime.now().microsecondsSinceEpoch}',
          speaker: VoiceSpeaker.user,
          text: trimmed,
          isDelta: false,
          isFinal: true,
        ),
      );
    }

    _isInterpretingTurn = true;
    _safeNotify();

    try {
      final result = await _repository.interpretTurn(
        sessionId,
        utterance: trimmed,
        utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      );
      if (_isDisposed || _activeSession?.sessionId != sessionId) return;

      if (result.intent == 'PREPARE_SETTLEMENT') {
        _activeDraft = null;
        _activeQueryResult = null;
        _activeSettlementProposal = result.settlementProposal;
        _statusNote = result.clarificationQuestion;
      } else if (result.intent == 'FINANCIAL_QUERY') {
        _activeDraft = null;
        _activeSettlementProposal = null;
        _activeQueryResult = result.queryResult;
        _statusNote = null;
      } else if (result.draft.status == VoiceDraftStatus.cancelled) {
        _activeDraft = null;
        _draftSessionId = null;
        _activeSettlementProposal = null;
        _activeQueryResult = null;
        _statusNote = 'Expense draft canceled. Nothing was saved.';
      } else if (result.draft.hasVisibleContent) {
        _activeSettlementProposal = null;
        _activeQueryResult = null;
        _activeDraft = result.draft;
        _draftSessionId = sessionId;
        _statusNote = null;
      }

      final speech = result.assistantSpeech.trim();
      final shouldSurfaceSpeech =
          speech.isNotEmpty &&
          (result.intent != 'CHITCHAT_OR_QUESTION' ||
              result.draft.hasVisibleContent ||
              result.settlementProposal != null ||
              result.queryResult != null ||
              appendUserBubble ||
              result.draft.status == VoiceDraftStatus.cancelled);

      if (shouldSurfaceSpeech) {
        _upsertTranscript(
          VoiceTransportTranscriptEvent(
            itemId:
                'asst_draft_${result.draft.turnCount}_${DateTime.now().microsecondsSinceEpoch}',
            speaker: VoiceSpeaker.assistant,
            text: speech,
            isDelta: false,
            isFinal: true,
          ),
        );
        if (_transport.isConnected) {
          unawaited(_transport.speakText(speech));
        }
      }
    } catch (e) {
      if (!_isDisposed && _activeSession?.sessionId == sessionId) {
        _statusNote = e.toString().replaceFirst('Bad state: ', '');
      }
    } finally {
      if (!_isDisposed) {
        _isInterpretingTurn = false;
        _safeNotify();
      }
    }
  }

  void clearTemporaryTranscripts() {
    _transcripts.clear();
    _safeNotify();
  }

  void clearSessionReviewBuffers() {
    _transcripts.clear();
    _activeDraft = null;
    _draftSessionId = null;
    _activeSettlementProposal = null;
    _activeQueryResult = null;
    _safeNotify();
  }

  /// Automatically halts audio capture when the app moves to background
  /// so no background microphone recording ever occurs.
  Future<void> handleAppLifecycleState(AppLifecycleState lifecycleState) async {
    if (lifecycleState == AppLifecycleState.paused ||
        lifecycleState == AppLifecycleState.hidden ||
        lifecycleState == AppLifecycleState.detached) {
      _isHoldingToTalk = false;
      if (isSessionActive) {
        await disconnect(
          statusMessage:
              'Voice session ended cleanly when EvenBill moved to background.',
          clearTranscriptBuffers: false,
        );
      } else if (_state == VoiceConnectionState.checkingPermission) {
        _connectGeneration++;
        _state = VoiceConnectionState.idle;
        _safeNotify();
      }
    }
  }

  void _startExpiryWatchdog(VoiceSessionCredentials session) {
    _cancelExpiryTimer();
    final remaining = session.expiresAt.difference(DateTime.now().toUtc());
    final duration = remaining.isNegative
        ? const Duration(seconds: 1)
        : remaining;
    _expiryTimer = Timer(duration, () {
      if (!_isDisposed && isSessionActive) {
        unawaited(
          disconnect(
            statusMessage: 'Temporary voice session expired. Tap Start Voice to continue in a new session.',
          ),
        );
      }
    });
  }

  void _cancelExpiryTimer() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
  }

  Future<void> _cleanupTransportOnly() async {
    if (!_transport.isConnected) return;
    try {
      await _transport.disconnect();
    } catch (_) {}
  }

  Future<void> _safeEndBackendSession(
    String sessionId, {
    String? callId,
  }) async {
    try {
      await _repository.endSession(sessionId, callId: callId);
    } catch (_) {}
  }

  void _onTransportEvent(VoiceTransportEvent event) {
    if (_isDisposed) return;

    if (event is VoiceTransportConnected) {
      _activeCallId = event.callId;
      _state = VoiceConnectionState.connected;
      _safeNotify();
      return;
    }

    if (event is VoiceTransportDisconnected) {
      _releaseSessionAfterTransportEnd();
      _state = VoiceConnectionState.disconnected;
      _statusNote = event.reason;
      _safeNotify();
      return;
    }

    if (event is VoiceTransportError) {
      _releaseSessionAfterTransportEnd();
      _errorMessage = event.message;
      _state = VoiceConnectionState.error;
      _safeNotify();
      return;
    }

    if (event is VoiceTransportSpeechActivity) {
      _userSpeaking = event.userSpeaking;
      _assistantSpeaking = event.assistantSpeaking;
      if (_userSpeaking) {
        _updateLevel(math.max(_inputLevel, 0.55));
      } else if (_assistantSpeaking) {
        _updateLevel(0.42);
      } else {
        _updateLevel(0.10);
      }
      _syncLiveState();
      _safeNotify();
      return;
    }

    if (event is VoiceTransportAudioLevel) {
      _updateLevel(event.level);
      _safeNotify();
      return;
    }

    if (event is VoiceTransportTranscriptEvent) {
      _upsertTranscript(event);
      _safeNotify();
      if (event.speaker == VoiceSpeaker.user &&
          event.isFinal &&
          event.text.trim().isNotEmpty &&
          _activeSession != null) {
        unawaited(
          _enqueueTurnInterpretation(event.text, appendUserBubble: false),
        );
      }
    }
  }

  void _upsertTranscript(VoiceTransportTranscriptEvent event) {
    final idx = _transcripts.indexWhere((t) => t.id == event.itemId);
    if (idx == -1) {
      _transcripts.add(
        VoiceTranscriptEntry(
          id: event.itemId,
          speaker: event.speaker,
          text: event.text,
          isFinal: event.isFinal,
          timestamp: DateTime.now(),
        ),
      );
    } else {
      final existing = _transcripts[idx];
      final nextText = event.isDelta
          ? '${existing.text}${event.text}'
          : event.text;
      _transcripts[idx] = existing.copyWith(
        text: nextText,
        isFinal: event.isFinal,
        timestamp: DateTime.now(),
      );
    }
  }

  void _updateLevel(double raw) {
    _inputLevel = raw.clamp(0.0, 1.0);
    final shifted = List<double>.from(_waveformBars.skip(1));
    final floor = isSessionActive ? 0.10 : 0.08;
    shifted.add(math.max(floor, _inputLevel));
    _waveformBars = shifted;
  }

  void _syncLiveState() {
    if (!isSessionActive) return;
    if (_assistantSpeaking) {
      _state = VoiceConnectionState.speaking;
    } else if (_userSpeaking || !_isMuted) {
      _state = VoiceConnectionState.listening;
    } else {
      _state = VoiceConnectionState.connected;
    }
  }

  void _releaseSessionAfterTransportEnd() {
    _cancelExpiryTimer();
    final sessionId = _activeSession?.sessionId;
    final callId = _activeCallId;
    _activeSession?.clearSecret();
    _activeSession = null;
    _activeCallId = null;
    _userSpeaking = false;
    _assistantSpeaking = false;
    _isMuted = false;
    _updateLevel(0.0);
    unawaited(_cleanupTransportOnly());
    if (sessionId != null && sessionId.isNotEmpty) {
      unawaited(_safeEndBackendSession(sessionId, callId: callId));
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cancelExpiryTimer();
    _transportSubscription?.cancel();
    _activeSession?.clearSecret();
    _transcripts.clear();
    _activeDraft = null;
    _draftSessionId = null;
    final sid = _activeSession?.sessionId;
    final cid = _activeCallId;
    _activeSession = null;
    _activeCallId = null;
    if (sid != null && sid.isNotEmpty) {
      unawaited(_safeEndBackendSession(sid, callId: cid));
    }
    unawaited(_transport.dispose());
    super.dispose();
  }
}
