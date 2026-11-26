import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/di/injection.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/buttons/secondary_button.dart';
import 'voice_audio_transport.dart';
import 'voice_models.dart';
import 'voice_permission_service.dart';
import 'voice_repository.dart';
import 'voice_session_controller.dart';
import 'voice_waveform.dart';

class EvenBillVoiceScreen extends StatefulWidget {
  final VoidCallback onBack;
  final VoiceSessionController? controller;
  final VoiceSessionRepository? repository;
  final VoicePermissionService? permissionService;
  final VoiceAudioTransport? transport;

  const EvenBillVoiceScreen({
    super.key,
    required this.onBack,
    this.controller,
    this.repository,
    this.permissionService,
    this.transport,
  });

  @override
  State<EvenBillVoiceScreen> createState() => _EvenBillVoiceScreenState();
}

class _EvenBillVoiceScreenState extends State<EvenBillVoiceScreen>
    with WidgetsBindingObserver {
  late final VoiceSessionController _controller;
  late final bool _ownsController;
  final ScrollController _transcriptScrollController = ScrollController();
  bool _isExiting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.controller != null) {
      _controller = widget.controller!;
      _ownsController = false;
    } else {
      final platformLabel = kIsWeb
          ? 'web'
          : (Platform.isIOS ? 'ios' : 'android');
      _controller = VoiceSessionController(
        repository: widget.repository ??
            ApiVoiceSessionRepository(apiClient: Injection.apiClient),
        permissionService:
            widget.permissionService ?? DeviceVoicePermissionService(),
        transport: widget.transport ?? FlutterWebRtcVoiceTransport(),
        clientPlatform: platformLabel,
      );
      _ownsController = true;
    }
    _controller.addListener(_onControllerUpdated);
  }

  void _onControllerUpdated() {
    if (!mounted) return;
    if (_transcriptScrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_transcriptScrollController.hasClients) {
          _transcriptScrollController.animateTo(
            _transcriptScrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(_controller.handleAppLifecycleState(state));
  }

  Future<void> _handleExit() async {
    if (_isExiting) return;
    _isExiting = true;
    try {
      if (_controller.isSessionActive) {
        await _controller.disconnect(clearTranscriptBuffers: true);
      } else {
        _controller.clearTemporaryTranscripts();
      }
      if (mounted) {
        widget.onBack();
      }
    } finally {
      _isExiting = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onControllerUpdated);
    _transcriptScrollController.dispose();
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _handleExit();
      },
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Scaffold(
            appBar: AppBar(
              leading: IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                tooltip: 'Back',
                onPressed: _handleExit,
              ),
              title: const Text('EvenBill Voice'),
              actions: [
                Container(
                  margin: const EdgeInsets.only(right: 14),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: (isDark
                            ? AppColors.mintAccent
                            : AppColors.forestGreen)
                        .withOpacity(0.12),
                    borderRadius: AppRadius.roundedPill,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.shield_outlined,
                        size: 14,
                        color: isDark
                            ? AppColors.mintAccent
                            : AppColors.forestGreen,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Phase 1 Preview',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: isDark
                              ? AppColors.mintAccent
                              : AppColors.forestGreen,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: AppSpacing.screenPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildPrivacyHeaderCard(isDark),
                    const SizedBox(height: AppSpacing.sm),
                    _buildLanguageChips(isDark),
                    const SizedBox(height: AppSpacing.sm),
                    _buildWaveformStageCard(isDark),
                    if (_controller.state == VoiceConnectionState.permissionDenied)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.sm),
                        child: _buildPermissionDeniedCard(isDark),
                      )
                    else if (_controller.state == VoiceConnectionState.error &&
                        _controller.errorMessage != null)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.sm),
                        child: _buildErrorCard(isDark),
                      )
                    else if (_controller.statusNote != null &&
                        _controller.statusNote!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.sm),
                        child: _buildInfoNoteBanner(isDark),
                      ),
                    const SizedBox(height: AppSpacing.sm),
                    SizedBox(
                      height: 210,
                      child: _buildTranscriptCard(isDark),
                    ),
                  ],
                ),
              ),
            ),
            bottomNavigationBar: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: _buildControlsDock(isDark),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPrivacyHeaderCard(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : AppColors.lightSurface,
        borderRadius: AppRadius.roundedMd,
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                  .withOpacity(0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.graphic_eq_rounded,
              size: 18,
              color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Temporary Voice • Hindi, English & Hinglish',
                  style: AppTypography.labelLarge(isDark).copyWith(fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  'Audio streams temporarily for real-time replies. No files saved and no financial changes are made.',
                  style: AppTypography.bodySmall(isDark),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLanguageChips(bool isDark) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: VoiceLanguage.values.map((lang) {
          final selected = _controller.selectedLanguage == lang;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(lang.shortLabel),
              selected: selected,
              onSelected: _controller.canChangeLanguage
                  ? (_) => _controller.setLanguage(lang)
                  : null,
              selectedColor: isDark
                  ? AppColors.mintAccent.withOpacity(0.24)
                  : AppColors.forestGreen.withOpacity(0.14),
              labelStyle: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                    : (isDark
                        ? AppColors.darkTextSecondary
                        : AppColors.lightTextSecondary),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildWaveformStageCard(bool isDark) {
    final badge = _statusBadgeConfig(isDark);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: AppRadius.roundedLg,
        border: Border.all(
          color: _controller.isSessionActive
              ? (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                  .withOpacity(0.45)
              : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                key: const Key('voice_connection_badge'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: badge.color.withOpacity(0.14),
                  borderRadius: AppRadius.roundedPill,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: badge.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      badge.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: badge.color,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkCardSubtle
                      : AppColors.lightCardSubtle,
                  borderRadius: AppRadius.roundedPill,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _controller.isSpeakerOn
                          ? Icons.headset_mic_rounded
                          : Icons.phone_in_talk_rounded,
                      size: 13,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.lightTextSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _controller.isSpeakerOn
                          ? 'Headset / Speaker'
                          : 'Earpiece',
                      style: AppTypography.bodySmall(isDark)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          VoiceWaveform(
            bars: _controller.waveformBars,
            isActive: _controller.isSessionActive,
            isSpeaking:
                _controller.userSpeaking || _controller.assistantSpeaking,
            isMuted: _controller.isMuted,
          ),
          const SizedBox(height: 6),
          Text(
            _activitySubtitle(),
            key: const Key('voice_activity_subtitle'),
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(isDark).copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  ({String label, Color color}) _statusBadgeConfig(bool isDark) {
    final activeAccent = isDark ? AppColors.mintAccent : AppColors.forestGreen;
    switch (_controller.state) {
      case VoiceConnectionState.idle:
        return (
          label: 'Ready',
          color: isDark
              ? AppColors.darkTextSecondary
              : AppColors.lightTextSecondary,
        );
      case VoiceConnectionState.checkingPermission:
        return (label: 'Checking Mic', color: AppColors.warningAmber);
      case VoiceConnectionState.permissionDenied:
        return (label: 'Mic Denied', color: AppColors.negativeRed);
      case VoiceConnectionState.creatingSession:
        return (label: 'Creating Session', color: AppColors.warningAmber);
      case VoiceConnectionState.connecting:
        return (label: 'Connecting', color: AppColors.warningAmber);
      case VoiceConnectionState.connected:
        return (
          label: _controller.isMuted ? 'Muted' : 'Connected',
          color: _controller.isMuted ? AppColors.warningAmber : activeAccent,
        );
      case VoiceConnectionState.listening:
        return (
          label: _controller.isMuted ? 'Muted' : 'Listening',
          color: _controller.isMuted ? AppColors.warningAmber : activeAccent,
        );
      case VoiceConnectionState.speaking:
        return (
          label: 'Assistant Speaking',
          color: isDark ? AppColors.mintAccent : AppColors.evergreen,
        );
      case VoiceConnectionState.error:
        return (label: 'Connection Error', color: AppColors.negativeRed);
      case VoiceConnectionState.disconnected:
        return (
          label: 'Disconnected',
          color: isDark
              ? AppColors.darkTextSecondary
              : AppColors.lightTextSecondary,
        );
    }
  }

  String _activitySubtitle() {
    switch (_controller.state) {
      case VoiceConnectionState.idle:
        return 'Tap Start Voice when ready. Mic stays off until you start.';
      case VoiceConnectionState.checkingPermission:
        return 'Checking microphone access...';
      case VoiceConnectionState.permissionDenied:
        return 'Microphone access is disabled.';
      case VoiceConnectionState.creatingSession:
        return 'Authenticating temporary voice session...';
      case VoiceConnectionState.connecting:
        return 'Opening encrypted WebRTC audio channel...';
      case VoiceConnectionState.connected:
        return _controller.isMuted
            ? 'Microphone muted'
            : 'Connected cleanly. Start speaking anytime.';
      case VoiceConnectionState.listening:
        if (_controller.isMuted) {
          return 'Microphone muted — tap Unmute to speak';
        }
        return _controller.userSpeaking
            ? 'Hearing your voice...'
            : 'Listening in Hindi, English & Hinglish...';
      case VoiceConnectionState.speaking:
        return 'EvenBill Voice is speaking...';
      case VoiceConnectionState.error:
        return 'Session interrupted. Tap Retry to reconnect.';
      case VoiceConnectionState.disconnected:
        return 'Session ended cleanly. Temporary audio cleared.';
    }
  }

  Widget _buildPermissionDeniedCard(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.negativeRed.withOpacity(isDark ? 0.16 : 0.08),
        borderRadius: AppRadius.roundedMd,
        border: Border.all(color: AppColors.negativeRed.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.mic_off_rounded,
                  size: 18, color: AppColors.negativeRed),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Microphone Permission Needed',
                  style: AppTypography.labelLarge(isDark)
                      .copyWith(color: AppColors.negativeRed),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _controller.errorMessage ??
                'Allow microphone permission to start a live voice conversation.',
            style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SecondaryButton(
                  label: 'Try Again',
                  onPressed: () => _controller.retry(),
                ),
              ),
              if (_controller.isPermissionPermanentlyDenied) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: PrimaryButton(
                    label: 'Open Settings',
                    onPressed: () => _controller.openAppSettings(),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.negativeRed.withOpacity(isDark ? 0.16 : 0.08),
        borderRadius: AppRadius.roundedMd,
        border: Border.all(color: AppColors.negativeRed.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.wifi_off_rounded,
              size: 18, color: AppColors.negativeRed),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _controller.errorMessage ?? 'Unable to connect to voice session.',
              style: AppTypography.bodyMedium(isDark).copyWith(fontSize: 12.5),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => _controller.retry(),
            child: const Text(
              'Retry',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoNoteBanner(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.warningAmber.withOpacity(isDark ? 0.16 : 0.1),
        borderRadius: AppRadius.roundedMd,
        border: Border.all(color: AppColors.warningAmber.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded,
              size: 16, color: AppColors.warningAmber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _controller.statusNote!,
              style: AppTypography.bodySmall(isDark).copyWith(
                fontWeight: FontWeight.w600,
                color: isDark ? AppColors.darkTextPrimary : AppColors.primaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTranscriptCard(bool isDark) {
    final entries = _controller.transcripts;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : Colors.white,
        borderRadius: AppRadius.roundedLg,
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Live Transcript', style: AppTypography.labelLarge(isDark)),
              const SizedBox(width: 8),
              Text(
                'Temporary only',
                style: AppTypography.bodySmall(isDark),
              ),
              const Spacer(),
              if (entries.isNotEmpty)
                TextButton(
                  onPressed: _controller.clearTemporaryTranscripts,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Clear', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          const Divider(height: 14),
          Expanded(
            child: entries.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'Live captions in Hindi, English, and Hinglish appear here while talking.',
                        textAlign: TextAlign.center,
                        style: AppTypography.bodyMedium(isDark).copyWith(
                          color: isDark
                              ? AppColors.darkTextMuted
                              : AppColors.lightTextMuted,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    controller: _transcriptScrollController,
                    itemCount: entries.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final isUser = entry.speaker == VoiceSpeaker.user;
                      final bubbleColor = isUser
                          ? (isDark
                              ? AppColors.mintAccent.withOpacity(0.16)
                              : AppColors.forestGreen.withOpacity(0.09))
                          : (isDark
                              ? AppColors.darkCardSubtle
                              : AppColors.lightCardSubtle);

                      return Align(
                        alignment: isUser
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 320),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: bubbleColor,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isUser ? 'You' : 'EvenBill Voice',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: isDark
                                      ? AppColors.mintAccent
                                      : AppColors.forestGreen,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                entry.text,
                                style: AppTypography.bodyMedium(isDark)
                                    .copyWith(fontSize: 13.5),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildControlsDock(bool isDark) {
    final isConnecting =
        _controller.state == VoiceConnectionState.checkingPermission ||
            _controller.state == VoiceConnectionState.creatingSession ||
            _controller.state == VoiceConnectionState.connecting;

    if (!_controller.isSessionActive) {
      return PrimaryButton(
        key: const Key('voice_start_button'),
        label: _controller.state == VoiceConnectionState.error
            ? 'Retry Voice'
            : 'Start Voice',
        icon: Icons.mic_rounded,
        isLoading: isConnecting,
        onPressed: isConnecting ? null : () => _controller.startSession(),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_controller.assistantSpeaking)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SecondaryButton(
              key: const Key('voice_interrupt_button'),
              label: 'Interrupt Reply',
              icon: Icons.stop_circle_outlined,
              onPressed: () => _controller.interruptAssistant(),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('voice_mute_button'),
                onPressed:
                    isConnecting ? null : () => _controller.toggleMute(),
                icon: Icon(
                  _controller.isMuted
                      ? Icons.mic_off_rounded
                      : Icons.mic_rounded,
                ),
                label: Text(_controller.isMuted ? 'Unmute' : 'Mute'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('voice_speaker_button'),
                onPressed: () => _controller.toggleSpeakerphone(),
                icon: Icon(
                  _controller.isSpeakerOn
                      ? Icons.volume_up_rounded
                      : Icons.hearing_rounded,
                ),
                label: Text(_controller.isSpeakerOn ? 'Speaker' : 'Earpiece'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                key: const Key('voice_disconnect_button'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.negativeRed,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => _controller.disconnect(
                  statusMessage: 'Disconnected cleanly.',
                  clearTranscriptBuffers: true,
                ),
                icon: const Icon(Icons.call_end_rounded),
                label: const Text('End'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
