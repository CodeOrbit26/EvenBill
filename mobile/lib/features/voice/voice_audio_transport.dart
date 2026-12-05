import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'voice_models.dart';

export 'voice_audio_transport_ws.dart';

@immutable
sealed class VoiceTransportEvent {
  const VoiceTransportEvent();
}

class VoiceTransportConnected extends VoiceTransportEvent {
  final String? callId;
  const VoiceTransportConnected({this.callId});
}

class VoiceTransportDisconnected extends VoiceTransportEvent {
  final String? reason;
  const VoiceTransportDisconnected({this.reason});
}

class VoiceTransportError extends VoiceTransportEvent {
  final String message;
  const VoiceTransportError(this.message);
}

class VoiceTransportSpeechActivity extends VoiceTransportEvent {
  final bool userSpeaking;
  final bool assistantSpeaking;
  const VoiceTransportSpeechActivity({
    required this.userSpeaking,
    required this.assistantSpeaking,
  });
}

class VoiceTransportAudioLevel extends VoiceTransportEvent {
  final double level;
  const VoiceTransportAudioLevel(this.level);
}

class VoiceTransportTranscriptEvent extends VoiceTransportEvent {
  final String itemId;
  final VoiceSpeaker speaker;
  final String text;
  final bool isDelta;
  final bool isFinal;

  const VoiceTransportTranscriptEvent({
    required this.itemId,
    required this.speaker,
    required this.text,
    required this.isDelta,
    required this.isFinal,
  });
}

abstract class VoiceAudioTransport {
  Stream<VoiceTransportEvent> get events;
  bool get isConnected;

  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  });

  Future<void> setMuted(bool muted);
  Future<void> setSpeakerphoneEnabled(bool enabled);
  Future<void> interruptAssistant();
  Future<void> speakText(String text);
  Future<void> commitInputAudio();
  Future<void> clearInputAudioBuffer();
  Future<void> disconnect();
  Future<void> dispose();
}

String sanitizeVoiceProviderErrorMessage(Object? rawMessage) {
  final text = (rawMessage ?? '').toString().trim();
  if (text.isEmpty) return 'Realtime audio error occurred.';
  final redacted = text
      .replaceAll(RegExp(r'\bsk-[A-Za-z0-9_-]{8,}\b'), '[REDACTED]')
      .replaceAll(RegExp(r'\bek_[A-Za-z0-9_-]{8,}\b'), '[REDACTED]')
      .replaceAll(RegExp(r'\bAIza[0-9A-Za-z_-]{16,}\b'), '[REDACTED]')
      .replaceAll(RegExp(r'\beb_ws_[A-Za-z0-9_-]{8,}\b'), '[REDACTED]')
      .replaceAll(
        RegExp(r'Bearer\s+[A-Za-z0-9\-_.~+/]+=*', caseSensitive: false),
        'Bearer [REDACTED]',
      );
  return redacted.length > 240
      ? '${redacted.substring(0, 240)}...'
      : redacted;
}

/// Real-time WebRTC voice transport connecting directly to OpenAI Realtime
/// using short-lived ephemeral credentials and explicit Android/iOS audio focus handling.
class FlutterWebRtcVoiceTransport implements VoiceAudioTransport {
  final StreamController<VoiceTransportEvent> _eventsController =
      StreamController<VoiceTransportEvent>.broadcast();

  RTCPeerConnection? _peerConnection;
  RTCDataChannel? _dataChannel;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  Timer? _audioLevelTimer;
  String? _callId;
  bool _isConnected = false;
  bool _isMuted = false;
  bool _isDisposed = false;
  bool _userSpeaking = false;
  bool _assistantSpeaking = false;
  int _connectNonce = 0;

  @visibleForTesting
  static String buildCallsEndpointUrl(String webrtcUrl) => webrtcUrl.trim();

  @visibleForTesting
  static String sanitizeProviderErrorMessage(Object? rawMessage) =>
      sanitizeVoiceProviderErrorMessage(rawMessage);

  @override
  Stream<VoiceTransportEvent> get events => _eventsController.stream;

  @override
  bool get isConnected => _isConnected;

  String? get callId => _callId;

  void _emit(VoiceTransportEvent event) {
    if (!_isDisposed && !_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  @override
  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  }) async {
    final opNonce = ++_connectNonce;
    await _cleanupResourcesOnly();
    if (_isDisposed || opNonce != _connectNonce) return;

    final secret = credentials.clientSecret;
    if (secret == null || secret.isEmpty) {
      throw StateError('Missing short-lived Realtime session credential.');
    }

    try {
      await _configurePlatformAudioSession(speakerOn: speakerOn);
      if (_isDisposed || opNonce != _connectNonce) return;

      _localStream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': false,
      });
      if (_isDisposed || opNonce != _connectNonce) {
        await _cleanupResourcesOnly();
        return;
      }

      final pc = await createPeerConnection(<String, dynamic>{
        'sdpSemantics': 'unified-plan',
        'iceServers': <dynamic>[],
      });
      if (_isDisposed || opNonce != _connectNonce) {
        try {
          await pc.close();
          await pc.dispose();
        } catch (_) {}
        await _cleanupResourcesOnly();
        return;
      }
      _peerConnection = pc;

      for (final track in _localStream!.getAudioTracks()) {
        await pc.addTrack(track, _localStream!);
      }

      pc.onTrack = (RTCTrackEvent event) async {
        if (event.track.kind == 'audio') {
          event.track.enabled = true;
          if (event.streams.isNotEmpty) {
            _remoteStream = event.streams.first;
            for (final t in _remoteStream!.getAudioTracks()) {
              t.enabled = true;
            }
          }
          await setSpeakerphoneEnabled(speakerOn);
        }
      };

      pc.onConnectionState = (RTCPeerConnectionState state) {
        if (_isDisposed || opNonce != _connectNonce) return;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          _isConnected = false;
          _stopAudioLevelPolling();
          unawaited(_cleanupResourcesOnly());
          _emit(
            const VoiceTransportError(
              'Voice connection lost due to a network interruption.',
            ),
          );
        } else if (state ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
            state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          final wasConnected = _isConnected;
          _isConnected = false;
          _stopAudioLevelPolling();
          unawaited(_cleanupResourcesOnly());
          if (wasConnected) {
            _emit(
              const VoiceTransportDisconnected(
                reason: 'Voice connection closed.',
              ),
            );
          }
        }
      };

      final dcInit = RTCDataChannelInit()..ordered = true;
      final dc = await pc.createDataChannel(
        credentials.dataChannelName,
        dcInit,
      );
      _dataChannel = dc;

      dc.onMessage = (RTCDataChannelMessage message) {
        if (!message.isBinary) {
          _handleServerEventJson(message.text);
        }
      };

      final offer = await pc.createOffer(<String, dynamic>{
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': false,
      });
      await pc.setLocalDescription(offer);
      await _waitForIceGathering(pc);
      if (_isDisposed || opNonce != _connectNonce) {
        await _cleanupResourcesOnly();
        return;
      }

      final localDesc = await pc.getLocalDescription();
      final sdpOffer = (localDesc?.sdp != null && localDesc!.sdp!.isNotEmpty)
          ? localDesc.sdp
          : offer.sdp;
      if (sdpOffer == null || sdpOffer.isEmpty) {
        throw StateError('Failed to generate local WebRTC audio offer.');
      }

      final exchangeDio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 12),
          sendTimeout: const Duration(seconds: 12),
          receiveTimeout: const Duration(seconds: 18),
        ),
      );

      final callsUrl = buildCallsEndpointUrl(credentials.webrtcUrl);

      final sdpResponse = await exchangeDio.post<String>(
        callsUrl,
        data: sdpOffer,
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer $secret',
            'Content-Type': 'application/sdp',
          },
          responseType: ResponseType.plain,
        ),
      );

      credentials.clearSecret();
      if (_isDisposed || opNonce != _connectNonce) {
        await _cleanupResourcesOnly();
        return;
      }

      final answerSdp = sdpResponse.data ?? '';
      if (answerSdp.isEmpty) {
        throw StateError('Realtime server returned an empty SDP answer.');
      }

      final locationHeader = sdpResponse.headers.value('location');
      if (locationHeader != null && locationHeader.isNotEmpty) {
        final segments =
            Uri.tryParse(locationHeader)?.pathSegments ??
            locationHeader.split('/');
        final nonEmpty = segments.where((s) => s.isNotEmpty).toList();
        if (nonEmpty.isNotEmpty) {
          _callId = nonEmpty.last;
        }
      }

      await pc.setRemoteDescription(RTCSessionDescription(answerSdp, 'answer'));
      if (_isDisposed || opNonce != _connectNonce) {
        await _cleanupResourcesOnly();
        return;
      }

      _isConnected = true;
      _startAudioLevelPolling();
      _emit(VoiceTransportConnected(callId: _callId));
    } catch (e) {
      credentials.clearSecret();
      await disconnect();
      if (e is DioException) {
        final code = e.response?.statusCode;
        if (code == 401 || code == 403) {
          throw StateError(
            'Voice session credential expired or was rejected. Please retry.',
          );
        }
        if (code == 429) {
          throw StateError(
            'Voice service rate limit reached. Please wait a moment and try again.',
          );
        }
        if (code != null && code >= 400) {
          final sanitized = sanitizeProviderErrorMessage(e.response?.data);
          throw StateError(
            sanitized.isNotEmpty
                ? 'Voice provider error (HTTP $code): $sanitized'
                : 'Voice service rejected the audio session (HTTP $code). Please retry.',
          );
        }
        throw StateError(
          'Unable to connect to real-time voice service. Please check your network.',
        );
      }
      rethrow;
    }
  }

  Future<void> _waitForIceGathering(
    RTCPeerConnection pc, {
    Duration timeout = const Duration(milliseconds: 1200),
  }) async {
    try {
      final current = await pc.getIceGatheringState();
      if (current == RTCIceGatheringState.RTCIceGatheringStateComplete) {
        return;
      }
      final completer = Completer<void>();
      pc.onIceGatheringState = (RTCIceGatheringState state) {
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
            !completer.isCompleted) {
          completer.complete();
        }
      };
      await completer.future.timeout(timeout, onTimeout: () {});
    } catch (_) {
      // Best-effort wait; proceed with available local description SDP.
    }
  }

  Future<void> _configurePlatformAudioSession({required bool speakerOn}) async {
    if (kIsWeb) return;
    try {
      if (Platform.isAndroid) {
        await Helper.setAndroidAudioConfiguration(
          AndroidAudioConfiguration.communication,
        );
        await setSpeakerphoneEnabled(speakerOn);
      } else if (Platform.isIOS) {
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playAndRecord,
            appleAudioCategoryOptions: {
              AppleAudioCategoryOption.allowBluetooth,
              if (speakerOn) AppleAudioCategoryOption.defaultToSpeaker,
            },
            appleAudioMode: AppleAudioMode.voiceChat,
          ),
        );
        await Helper.ensureAudioSession();
        await setSpeakerphoneEnabled(speakerOn);
      }
    } catch (_) {
      // Non-fatal on unsupported/headless runtimes
    }
  }

  void _sendClientEvent(Map<String, dynamic> event) {
    final dc = _dataChannel;
    if (dc == null || dc.state != RTCDataChannelState.RTCDataChannelOpen) {
      return;
    }
    try {
      dc.send(RTCDataChannelMessage(jsonEncode(event)));
    } catch (_) {}
  }

  void _handleServerEventJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final type = (decoded['type'] ?? '').toString();

      switch (type) {
        case 'input_audio_buffer.speech_started':
          _userSpeaking = true;
          _assistantSpeaking = false;
          _emit(
            const VoiceTransportSpeechActivity(
              userSpeaking: true,
              assistantSpeaking: false,
            ),
          );
          break;
        case 'input_audio_buffer.speech_stopped':
          _userSpeaking = false;
          _emit(
            VoiceTransportSpeechActivity(
              userSpeaking: false,
              assistantSpeaking: _assistantSpeaking,
            ),
          );
          break;
        case 'output_audio_buffer.started':
          _assistantSpeaking = true;
          _emit(
            VoiceTransportSpeechActivity(
              userSpeaking: _userSpeaking,
              assistantSpeaking: true,
            ),
          );
          break;
        case 'output_audio_buffer.stopped':
        case 'output_audio_buffer.cleared':
        case 'response.output_audio.done':
        case 'response.done':
          _assistantSpeaking = false;
          _emit(
            VoiceTransportSpeechActivity(
              userSpeaking: _userSpeaking,
              assistantSpeaking: false,
            ),
          );
          break;
        case 'conversation.item.input_audio_transcription.delta':
          final itemId = (decoded['item_id'] ?? 'user_turn').toString();
          final delta = (decoded['delta'] ?? '').toString();
          if (delta.isNotEmpty) {
            _emit(
              VoiceTransportTranscriptEvent(
                itemId: 'user_$itemId',
                speaker: VoiceSpeaker.user,
                text: delta,
                isDelta: true,
                isFinal: false,
              ),
            );
          }
          break;
        case 'conversation.item.input_audio_transcription.completed':
          final itemId = (decoded['item_id'] ?? 'user_turn').toString();
          final transcript = (decoded['transcript'] ?? '').toString().trim();
          if (transcript.isNotEmpty) {
            _emit(
              VoiceTransportTranscriptEvent(
                itemId: 'user_$itemId',
                speaker: VoiceSpeaker.user,
                text: transcript,
                isDelta: false,
                isFinal: true,
              ),
            );
          }
          break;
        case 'response.output_audio_transcript.delta':
        case 'response.audio_transcript.delta':
          final itemId =
              (decoded['item_id'] ?? decoded['response_id'] ?? 'asst_turn')
                  .toString();
          final delta = (decoded['delta'] ?? '').toString();
          if (delta.isNotEmpty) {
            _assistantSpeaking = true;
            _emit(
              VoiceTransportTranscriptEvent(
                itemId: 'asst_$itemId',
                speaker: VoiceSpeaker.assistant,
                text: delta,
                isDelta: true,
                isFinal: false,
              ),
            );
          }
          break;
        case 'response.output_audio_transcript.done':
        case 'response.audio_transcript.done':
          final itemId =
              (decoded['item_id'] ?? decoded['response_id'] ?? 'asst_turn')
                  .toString();
          final transcript = (decoded['transcript'] ?? '').toString().trim();
          if (transcript.isNotEmpty) {
            _emit(
              VoiceTransportTranscriptEvent(
                itemId: 'asst_$itemId',
                speaker: VoiceSpeaker.assistant,
                text: transcript,
                isDelta: false,
                isFinal: true,
              ),
            );
          }
          break;
        case 'error':
          final errObj = decoded['error'];
          final errCode = errObj is Map<String, dynamic>
              ? (errObj['code'] ?? '').toString()
              : '';
          // Benign response lifecycle races must not tear down the whole WebRTC call
          if (errCode == 'response_cancel_not_active' ||
              errCode == 'conversation_already_has_active_response' ||
              errCode == 'input_audio_buffer_commit_empty') {
            break;
          }
          final rawMsg = errObj is Map<String, dynamic>
              ? errObj['message']
              : null;
          _emit(VoiceTransportError(sanitizeProviderErrorMessage(rawMsg)));
          break;
      }
    } catch (_) {}
  }

  void _startAudioLevelPolling() {
    _stopAudioLevelPolling();
    _audioLevelTimer = Timer.periodic(const Duration(milliseconds: 140), (
      _,
    ) async {
      final pc = _peerConnection;
      if (!_isConnected || pc == null || _isMuted) {
        _emit(const VoiceTransportAudioLevel(0.0));
        return;
      }
      try {
        final reports = await pc.getStats();
        double? level;
        for (final report in reports) {
          final v = report.values;
          final rawLevel = v['audioLevel'] ?? v['audioInputLevel'];
          if (rawLevel is num) {
            final normalized = rawLevel > 1.0
                ? (rawLevel / 32767.0).clamp(0.0, 1.0)
                : rawLevel.toDouble().clamp(0.0, 1.0);
            if (level == null || normalized > level) {
              level = normalized;
            }
          }
        }
        if (level != null) {
          _emit(VoiceTransportAudioLevel(level));
        }
      } catch (_) {}
    });
  }

  void _stopAudioLevelPolling() {
    _audioLevelTimer?.cancel();
    _audioLevelTimer = null;
  }

  @override
  Future<void> setMuted(bool muted) async {
    _isMuted = muted;
    final tracks = _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      try {
        await Helper.setMicrophoneMute(muted, track);
      } catch (_) {
        track.enabled = !muted;
      }
    }
    if (muted) {
      _userSpeaking = false;
      _emit(const VoiceTransportAudioLevel(0.0));
      _emit(
        VoiceTransportSpeechActivity(
          userSpeaking: false,
          assistantSpeaking: _assistantSpeaking,
        ),
      );
    }
  }

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {
    if (kIsWeb) return;
    try {
      if (enabled) {
        await Helper.setSpeakerphoneOnButPreferBluetooth();
      } else {
        await Helper.setSpeakerphoneOn(false);
      }
    } catch (_) {}
  }

  @override
  Future<void> interruptAssistant() async {
    _sendClientEvent({'type': 'response.cancel'});
    _sendClientEvent({'type': 'output_audio_buffer.clear'});
    _assistantSpeaking = false;
    _emit(
      VoiceTransportSpeechActivity(
        userSpeaking: _userSpeaking,
        assistantSpeaking: false,
      ),
    );
  }

  @override
  Future<void> speakText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _sendClientEvent({
      'type': 'response.create',
      'response': {
        'instructions':
            'Speak this exact clarification or draft update naturally and concisely in the user language without inventing or altering any amounts, names, or financial facts: $trimmed',
      },
    });
  }

  @override
  Future<void> commitInputAudio() async {
    _sendClientEvent({'type': 'input_audio_buffer.commit'});
  }

  @override
  Future<void> clearInputAudioBuffer() async {
    _sendClientEvent({'type': 'input_audio_buffer.clear'});
  }

  @override
  Future<void> disconnect() async {
    _connectNonce++;
    await _cleanupResourcesOnly();
  }

  Future<void> _cleanupResourcesOnly() async {
    _isConnected = false;
    _isMuted = false;
    _userSpeaking = false;
    _assistantSpeaking = false;
    _stopAudioLevelPolling();

    final dc = _dataChannel;
    _dataChannel = null;
    if (dc != null) {
      try {
        await dc.close();
      } catch (_) {}
    }

    final localStream = _localStream;
    _localStream = null;
    if (localStream != null) {
      for (final track in localStream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
      try {
        await localStream.dispose();
      } catch (_) {}
    }

    final remoteStream = _remoteStream;
    _remoteStream = null;
    if (remoteStream != null) {
      for (final track in remoteStream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
      try {
        await remoteStream.dispose();
      } catch (_) {}
    }

    final pc = _peerConnection;
    _peerConnection = null;
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
      try {
        await pc.dispose();
      } catch (_) {}
    }

    if (!kIsWeb && Platform.isAndroid) {
      try {
        await Helper.clearAndroidCommunicationDevice();
      } catch (_) {}
    }

    _callId = null;
    _emit(const VoiceTransportAudioLevel(0.0));
  }

  @override
  Future<void> dispose() async {
    _isDisposed = true;
    await disconnect();
    await _eventsController.close();
  }
}
