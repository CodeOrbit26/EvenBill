import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocket;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/constants/api_constants.dart';
import '../../core/di/injection.dart';
import '../../core/services/supabase_service.dart';
import 'voice_audio_transport.dart';
import 'voice_models.dart';

/// Abstraction over platform PCM16 capture/playback (Android AudioRecord/AudioTrack, iOS AVAudioEngine).
abstract class VoicePcmAudioBridge {
  Stream<Uint8List> get inputAudioStream;

  Future<void> start({
    int inputSampleRate = 16000,
    int outputSampleRate = 24000,
    bool speakerOn = true,
  });

  Future<void> writeAudio(Uint8List pcmBytes);
  Future<void> flushOutput();
  Future<void> setMuted(bool muted);
  Future<void> setSpeakerphoneEnabled(bool enabled);
  Future<void> stop();
}

/// Default MethodChannel + EventChannel bridge to native Android/iOS PCM audio.
class MethodChannelVoicePcmBridge implements VoicePcmAudioBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.evenbill.evenbill/voice_audio',
  );
  static const EventChannel _streamChannel = EventChannel(
    'com.evenbill.evenbill/voice_audio_stream',
  );

  Stream<Uint8List>? _cachedStream;

  @override
  Stream<Uint8List> get inputAudioStream {
    _cachedStream ??= _streamChannel
        .receiveBroadcastStream()
        .where((event) => event is Uint8List || event is List<int>)
        .map(
          (event) => event is Uint8List
              ? event
              : Uint8List.fromList(event as List<int>),
        );
    return _cachedStream!;
  }

  @override
  Future<void> start({
    int inputSampleRate = 16000,
    int outputSampleRate = 24000,
    bool speakerOn = true,
  }) async {
    await _channel.invokeMethod<void>('start', {
      'inputSampleRate': inputSampleRate,
      'outputSampleRate': outputSampleRate,
      'speakerOn': speakerOn,
    });
  }

  @override
  Future<void> writeAudio(Uint8List pcmBytes) async {
    if (pcmBytes.isEmpty) return;
    await _channel.invokeMethod<void>('writeAudio', {'bytes': pcmBytes});
  }

  @override
  Future<void> flushOutput() async {
    await _channel.invokeMethod<void>('flushOutput');
  }

  @override
  Future<void> setMuted(bool muted) async {
    await _channel.invokeMethod<void>('setMuted', {'muted': muted});
  }

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {
    await _channel.invokeMethod<void>('setSpeakerphone', {'enabled': enabled});
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }
}

/// Lightweight WebSocket abstraction so live WS and unit-test sockets share one code path.
abstract class VoiceWebSocketChannel {
  Stream<dynamic> get stream;
  void sendText(String text);
  Future<void> close();
}

class _DartIoVoiceWebSocketChannel implements VoiceWebSocketChannel {
  final WebSocket _socket;

  _DartIoVoiceWebSocketChannel(this._socket);

  @override
  Stream<dynamic> get stream => _socket;

  @override
  void sendText(String text) => _socket.add(text);

  @override
  Future<void> close() async {
    await _socket.close();
  }
}

typedef VoiceWebSocketConnector =
    Future<VoiceWebSocketChannel> Function(
      Uri uri, {
      Map<String, dynamic>? headers,
    });

Future<VoiceWebSocketChannel> _defaultWebSocketConnector(
  Uri uri, {
  Map<String, dynamic>? headers,
}) async {
  final socket = await WebSocket.connect(uri.toString(), headers: headers);
  return _DartIoVoiceWebSocketChannel(socket);
}

Future<String?> _defaultAccessTokenProvider() async {
  final supaToken = SupabaseService.client?.auth.currentSession?.accessToken;
  if (supaToken != null && supaToken.trim().isNotEmpty) {
    return supaToken.trim();
  }
  return Injection.apiClient.tokenStorage.getAccessToken();
}

/// Computes normalized RMS [0.0..1.0] from 16-bit signed little-endian PCM frames.
double computePcm16RmsLevel(Uint8List bytes) {
  if (bytes.length < 2) return 0.0;
  final sampleCount = bytes.length ~/ 2;
  final data = ByteData.sublistView(bytes);
  double sumSquares = 0;
  for (var i = 0; i < sampleCount; i++) {
    final sample = data.getInt16(i * 2, Endian.little);
    final norm = sample / 32768.0;
    sumSquares += norm * norm;
  }
  final rms = math.sqrt(sumSquares / sampleCount);
  // Boost gentle mobile mic levels cleanly into 0.0..1.0 waveform visual range.
  return (rms * 3.2).clamp(0.0, 1.0);
}

/// Authenticated WebSocket transport streaming 16kHz PCM audio to EvenBill backend,
/// which relays server-side to Gemini Live without ever exposing GEMINI_API_KEY to clients.
class BackendWebSocketVoiceTransport implements VoiceAudioTransport {
  final StreamController<VoiceTransportEvent> _eventsController =
      StreamController<VoiceTransportEvent>.broadcast();
  final VoicePcmAudioBridge _pcmBridge;
  final VoiceWebSocketConnector _wsConnector;
  final Future<String?> Function() _accessTokenProvider;
  final String Function() _apiBaseUrlProvider;

  VoiceWebSocketChannel? _socket;
  StreamSubscription<dynamic>? _wsSub;
  StreamSubscription<Uint8List>? _micSub;
  bool _isConnected = false;
  bool _isMuted = false;
  bool _isDisposed = false;
  bool _userSpeaking = false;
  bool _assistantSpeaking = false;
  DateTime _lastLevelEmit = DateTime.fromMillisecondsSinceEpoch(0);
  int _connectNonce = 0;

  BackendWebSocketVoiceTransport({
    VoicePcmAudioBridge? pcmBridge,
    VoiceWebSocketConnector? wsConnector,
    Future<String?> Function()? accessTokenProvider,
    String Function()? apiBaseUrlProvider,
  }) : _pcmBridge = pcmBridge ?? MethodChannelVoicePcmBridge(),
       _wsConnector = wsConnector ?? _defaultWebSocketConnector,
       _accessTokenProvider = accessTokenProvider ?? _defaultAccessTokenProvider,
       _apiBaseUrlProvider = apiBaseUrlProvider ?? (() => ApiConstants.baseUrl);

  @override
  Stream<VoiceTransportEvent> get events => _eventsController.stream;

  @override
  bool get isConnected => _isConnected;

  static Uri buildWebSocketUri(
    VoiceSessionCredentials credentials, {
    required String apiBaseUrl,
  }) {
    final rawStream = (credentials.streamUrl ?? '').trim();
    final targetPath = rawStream.isNotEmpty
        ? rawStream
        : '/api/v1/voice/sessions/${credentials.sessionId}/stream';

    if (targetPath.startsWith('ws://') || targetPath.startsWith('wss://')) {
      return Uri.parse(targetPath);
    }

    final baseUri = Uri.parse(apiBaseUrl.trim());
    final resolved = baseUri.resolve(targetPath);
    final wsScheme = resolved.scheme == 'http' ? 'ws' : 'wss';
    return resolved.replace(scheme: wsScheme);
  }

  void _emit(VoiceTransportEvent event) {
    if (!_isDisposed && !_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  void _sendJson(Map<String, dynamic> payload) {
    final socket = _socket;
    if (socket == null || !_isConnected) return;
    try {
      socket.sendText(jsonEncode(payload));
    } catch (_) {}
  }

  @override
  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  }) async {
    if (_isDisposed) {
      throw StateError('Voice transport has been disposed.');
    }
    await disconnect();
    final nonce = ++_connectNonce;

    final bearer = (await _accessTokenProvider())?.trim();
    if (bearer == null || bearer.isEmpty) {
      throw StateError('Authentication required to start voice streaming.');
    }

    final secret = (credentials.clientSecret ?? '').trim();
    if (secret.isEmpty) {
      throw StateError('Missing temporary voice stream ticket.');
    }

    final wsUri = buildWebSocketUri(
      credentials,
      apiBaseUrl: _apiBaseUrlProvider(),
    );

    final readyCompleter = Completer<void>();

    try {
      debugPrint('[VoiceWS] connecting uri=$wsUri');
      final socket = await _wsConnector(
        wsUri,
        headers: {
          'Authorization': 'Bearer $bearer',
          'X-Voice-Session-Token': secret,
        },
      );
      debugPrint('[VoiceWS] socket upgraded; waiting for session_ready');
      if (_isDisposed || nonce != _connectNonce) {
        await socket.close();
        return;
      }
      _socket = socket;

      _wsSub = socket.stream.listen(
        (raw) => _handleServerMessage(raw, readyCompleter),
        onError: (Object error) {
          final safeMsg = sanitizeVoiceProviderErrorMessage(error);
          debugPrint('[VoiceWS] socket error=$safeMsg');
          if (!readyCompleter.isCompleted) {
            readyCompleter.completeError(
              StateError('Unable to open voice stream: $safeMsg'),
            );
          } else {
            _emit(VoiceTransportError(safeMsg));
          }
        },
        onDone: () {
          debugPrint('[VoiceWS] socket done ready=${readyCompleter.isCompleted}');
          if (!readyCompleter.isCompleted) {
            readyCompleter.completeError(
              StateError('Voice relay closed before session initialized.'),
            );
            return;
          }
          if (_isConnected) {
            unawaited(_cleanupResourcesOnly());
            _emit(const VoiceTransportDisconnected(reason: 'Stream ended'));
          }
        },
        cancelOnError: false,
      );

      await readyCompleter.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () =>
            throw StateError('Timed out waiting for voice relay ready signal.'),
      );

      if (_isDisposed || nonce != _connectNonce) {
        await _cleanupResourcesOnly();
        return;
      }

      credentials.clearSecret();

      await _pcmBridge.start(
        inputSampleRate: 16000,
        outputSampleRate: 24000,
        speakerOn: speakerOn,
      );

      if (_isDisposed || nonce != _connectNonce) {
        await _cleanupResourcesOnly();
        return;
      }

      _micSub = _pcmBridge.inputAudioStream.listen((pcmBytes) {
        if (!_isConnected || _isMuted || pcmBytes.isEmpty) return;
        _socket?.sendText(
          jsonEncode({
            'type': 'audio_chunk',
            'mime_type': 'audio/pcm;rate=16000',
            'data': base64Encode(pcmBytes),
          }),
        );
        final now = DateTime.now();
        if (now.difference(_lastLevelEmit).inMilliseconds >= 70) {
          _lastLevelEmit = now;
          _emit(VoiceTransportAudioLevel(computePcm16RmsLevel(pcmBytes)));
        }
      });

      _isConnected = true;
      _emit(const VoiceTransportConnected(callId: null));
    } catch (e) {
      await _cleanupResourcesOnly();
      if (e is PlatformException) {
        throw StateError(
          e.message ?? 'Microphone audio capture could not start on this device.',
        );
      }
      rethrow;
    }
  }

  void _handleServerMessage(dynamic raw, Completer<void> readyCompleter) {
    if (raw is! String || raw.trim().isEmpty) return;
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      msg = decoded;
    } catch (_) {
      return;
    }

    final type = (msg['type'] ?? '').toString();
    debugPrint('[VoiceWS] rx type=$type');
    switch (type) {
      case 'session_ready':
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete();
        }
        return;
      case 'input_transcript':
        final text = (msg['text'] ?? '').toString();
        final itemId = (msg['item_id'] ?? 'user_ws').toString();
        final isFinal = msg['is_final'] as bool? ?? false;
        final isDelta = msg['is_delta'] as bool? ?? false;
        _userSpeaking = !isFinal;
        _emit(
          VoiceTransportSpeechActivity(
            userSpeaking: _userSpeaking,
            assistantSpeaking: _assistantSpeaking,
          ),
        );
        if (text.trim().isNotEmpty) {
          _emit(
            VoiceTransportTranscriptEvent(
              itemId: itemId,
              speaker: VoiceSpeaker.user,
              text: text,
              isDelta: isDelta,
              isFinal: isFinal,
            ),
          );
        }
        return;
      case 'output_transcript':
        final text = (msg['text'] ?? '').toString();
        if (text.trim().isEmpty) return;
        _emit(
          VoiceTransportTranscriptEvent(
            itemId: (msg['item_id'] ?? 'asst_ws').toString(),
            speaker: VoiceSpeaker.assistant,
            text: text,
            isDelta: msg['is_delta'] as bool? ?? false,
            isFinal: msg['is_final'] as bool? ?? false,
          ),
        );
        return;
      case 'audio_delta':
        final b64 = (msg['data'] ?? '').toString();
        if (b64.isEmpty) return;
        try {
          final bytes = base64Decode(b64);
          unawaited(_pcmBridge.writeAudio(bytes));
        } catch (_) {}
        return;
      case 'assistant_speech_started':
        _assistantSpeaking = true;
        _emit(
          VoiceTransportSpeechActivity(
            userSpeaking: _userSpeaking,
            assistantSpeaking: true,
          ),
        );
        return;
      case 'assistant_speech_stopped':
        _assistantSpeaking = false;
        _emit(
          VoiceTransportSpeechActivity(
            userSpeaking: _userSpeaking,
            assistantSpeaking: false,
          ),
        );
        return;
      case 'response_interrupted':
        _assistantSpeaking = false;
        unawaited(_pcmBridge.flushOutput());
        _emit(
          VoiceTransportSpeechActivity(
            userSpeaking: _userSpeaking,
            assistantSpeaking: false,
          ),
        );
        return;
      case 'session_ended':
        final reason = (msg['reason'] ?? 'ended').toString();
        unawaited(_cleanupResourcesOnly());
        _emit(VoiceTransportDisconnected(reason: reason));
        return;
      case 'error':
        final safeMsg = sanitizeVoiceProviderErrorMessage(
          msg['message'] ?? 'Voice streaming failed.',
        );
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(StateError(safeMsg));
        } else {
          _emit(VoiceTransportError(safeMsg));
        }
        return;
    }
  }

  @override
  Future<void> setMuted(bool muted) async {
    _isMuted = muted;
    await _pcmBridge.setMuted(muted);
  }

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) async {
    await _pcmBridge.setSpeakerphoneEnabled(enabled);
  }

  @override
  Future<void> interruptAssistant() async {
    if (!_isConnected) return;
    await _pcmBridge.flushOutput();
    _sendJson({'type': 'interrupt'});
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
    if (!_isConnected || trimmed.isEmpty) return;
    await _pcmBridge.flushOutput();
    _sendJson({'type': 'speak_text', 'text': trimmed});
  }

  @override
  Future<void> commitInputAudio() async {
    if (!_isConnected) return;
    _sendJson({'type': 'commit_audio'});
  }

  @override
  Future<void> clearInputAudioBuffer() async {
    if (!_isConnected) return;
    await _pcmBridge.flushOutput();
  }

  @override
  Future<void> disconnect() async {
    _connectNonce++;
    if (_isConnected) {
      _sendJson({'type': 'end'});
    }
    await _cleanupResourcesOnly();
  }

  Future<void> _cleanupResourcesOnly() async {
    _isConnected = false;
    _isMuted = false;
    _userSpeaking = false;
    _assistantSpeaking = false;

    final micSub = _micSub;
    _micSub = null;
    if (micSub != null) {
      await micSub.cancel();
    }

    await _pcmBridge.stop();

    final wsSub = _wsSub;
    _wsSub = null;
    if (wsSub != null) {
      await wsSub.cancel();
    }

    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _cleanupResourcesOnly();
    await _eventsController.close();
  }
}

/// Automatically routes between OpenAI Realtime (`webrtc`) and server-relayed Gemini Live (`backend_ws`)
/// while preserving the single VoiceAudioTransport interface expected by VoiceSessionController.
class AdaptiveVoiceAudioTransport implements VoiceAudioTransport {
  final VoiceAudioTransport _webrtcTransport;
  final VoiceAudioTransport _wsTransport;
  final StreamController<VoiceTransportEvent> _eventsController =
      StreamController<VoiceTransportEvent>.broadcast();

  StreamSubscription<VoiceTransportEvent>? _webrtcSub;
  StreamSubscription<VoiceTransportEvent>? _wsSub;
  VoiceAudioTransport? _activeTransport;
  bool _isDisposed = false;

  AdaptiveVoiceAudioTransport({
    VoiceAudioTransport? webrtcTransport,
    VoiceAudioTransport? wsTransport,
  }) : _webrtcTransport = webrtcTransport ?? FlutterWebRtcVoiceTransport(),
       _wsTransport = wsTransport ?? BackendWebSocketVoiceTransport() {
    _webrtcSub = _webrtcTransport.events.listen((e) {
      if (_activeTransport == _webrtcTransport && !_eventsController.isClosed) {
        _eventsController.add(e);
      }
    });
    _wsSub = _wsTransport.events.listen((e) {
      if (_activeTransport == _wsTransport && !_eventsController.isClosed) {
        _eventsController.add(e);
      }
    });
  }

  @override
  Stream<VoiceTransportEvent> get events => _eventsController.stream;

  @override
  bool get isConnected => _activeTransport?.isConnected ?? false;

  @override
  Future<void> connect(
    VoiceSessionCredentials credentials, {
    bool speakerOn = true,
  }) async {
    if (_isDisposed) {
      throw StateError('Voice transport has been disposed.');
    }
    final useBackendWs =
        credentials.transport == 'backend_ws' ||
        credentials.provider == 'gemini_live';
    final next = useBackendWs ? _wsTransport : _webrtcTransport;
    if (_activeTransport != null && _activeTransport != next) {
      await _activeTransport!.disconnect();
    }
    _activeTransport = next;
    await next.connect(credentials, speakerOn: speakerOn);
  }

  @override
  Future<void> setMuted(bool muted) =>
      _activeTransport?.setMuted(muted) ?? Future<void>.value();

  @override
  Future<void> setSpeakerphoneEnabled(bool enabled) =>
      _activeTransport?.setSpeakerphoneEnabled(enabled) ??
      Future<void>.value();

  @override
  Future<void> interruptAssistant() =>
      _activeTransport?.interruptAssistant() ?? Future<void>.value();

  @override
  Future<void> speakText(String text) =>
      _activeTransport?.speakText(text) ?? Future<void>.value();

  @override
  Future<void> commitInputAudio() =>
      _activeTransport?.commitInputAudio() ?? Future<void>.value();

  @override
  Future<void> clearInputAudioBuffer() =>
      _activeTransport?.clearInputAudioBuffer() ?? Future<void>.value();

  @override
  Future<void> disconnect() async {
    await _activeTransport?.disconnect();
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _webrtcSub?.cancel();
    await _wsSub?.cancel();
    await _webrtcTransport.dispose();
    await _wsTransport.dispose();
    await _eventsController.close();
  }
}
