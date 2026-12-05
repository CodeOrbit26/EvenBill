import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/buttons/secondary_button.dart';
import '../../screens/expenses/add_edit_expense_screen.dart';
import '../../screens/subscription/pro_paywall_screen.dart';
import 'voice_audio_transport.dart';
import 'voice_draft_card.dart';
import 'voice_models.dart';
import 'voice_permission_service.dart';
import 'voice_repository.dart';
import 'voice_session_controller.dart';
import 'voice_waveform.dart';

class EvenBillVoiceScreen extends StatefulWidget {
  final VoidCallback onBack;
  final ValueChanged<VoiceExpenseDraft>? onReviewDraft;
  final VoiceSessionController? controller;
  final VoiceSessionRepository? repository;
  final VoicePermissionService? permissionService;
  final VoiceAudioTransport? transport;
  final EntitlementModel? entitlement;

  const EvenBillVoiceScreen({
    super.key,
    required this.onBack,
    this.onReviewDraft,
    this.controller,
    this.repository,
    this.permissionService,
    this.transport,
    this.entitlement,
  });

  @override
  State<EvenBillVoiceScreen> createState() => _EvenBillVoiceScreenState();
}

class _EvenBillVoiceScreenState extends State<EvenBillVoiceScreen>
    with WidgetsBindingObserver {
  late final VoiceSessionController _controller;
  late final bool _ownsController;
  final ScrollController _transcriptScrollController = ScrollController();
  final TextEditingController _manualUtteranceController =
      TextEditingController();
  EntitlementModel? _entitlement;
  bool _checkingAccess = false;
  bool _showManualInput = false;
  bool _isExiting = false;

  bool get _hasVoiceAccess =>
      (_entitlement?.isPro ?? false) && (_entitlement?.voiceEnabled ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _entitlement = widget.entitlement ?? Injection.dataCache.cachedEntitlement;
    Injection.dataCache.entitlementNotifier.addListener(_onEntitlementChanged);
    if (widget.entitlement == null) {
      if (!_hasVoiceAccess) {
        _checkingAccess = true;
      }
      unawaited(_verifyEntitlementInBackground());
    }
    if (widget.controller != null) {
      _controller = widget.controller!;
      _ownsController = false;
    } else {
      final platformLabel = kIsWeb
          ? 'web'
          : (Platform.isIOS ? 'ios' : 'android');
      _controller = VoiceSessionController(
        repository:
            widget.repository ??
            ApiVoiceSessionRepository(apiClient: Injection.apiClient),
        permissionService:
            widget.permissionService ?? DeviceVoicePermissionService(),
        transport: widget.transport ?? AdaptiveVoiceAudioTransport(),
        clientPlatform: platformLabel,
      );
      _ownsController = true;
    }
    _controller.addListener(_onControllerUpdated);
  }

  void _onEntitlementChanged() {
    if (!mounted || widget.entitlement != null) return;
    final next = Injection.dataCache.cachedEntitlement;
    if (next == _entitlement) return;
    setState(() {
      _entitlement = next;
      _checkingAccess = false;
    });
    if (!_hasVoiceAccess && _controller.isSessionActive) {
      unawaited(_controller.disconnect(clearTranscriptBuffers: true));
    }
  }

  Future<void> _verifyEntitlementInBackground() async {
    try {
      final fetched = await Injection.dataCache.deduplicate<EntitlementModel>(
        'profile:entitlements',
        () => Injection.subscriptionRepository.getEntitlements().timeout(
          const Duration(seconds: 12),
        ),
      );
      Injection.dataCache.setEntitlement(fetched);
      if (!mounted) return;
      setState(() {
        _entitlement = fetched;
        _checkingAccess = false;
      });
      if (!_hasVoiceAccess && _controller.isSessionActive) {
        unawaited(_controller.disconnect(clearTranscriptBuffers: true));
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _checkingAccess = false);
    }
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
        _controller.clearSessionReviewBuffers();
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
    Injection.dataCache.entitlementNotifier.removeListener(
      _onEntitlementChanged,
    );
    _controller.removeListener(_onControllerUpdated);
    _transcriptScrollController.dispose();
    _manualUtteranceController.dispose();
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
      child: _checkingAccess
          ? Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: 'Back',
                  onPressed: _handleExit,
                ),
                title: const Text('EvenBill Voice'),
              ),
              body: const Center(child: CircularProgressIndicator()),
            )
          : !_hasVoiceAccess
          ? ProPaywallScreen(
              onBack: () => unawaited(_handleExit()),
              onUpgradeSuccess: () {
                final updated = Injection.dataCache.cachedEntitlement;
                if (!mounted) return;
                setState(() {
                  _entitlement = updated;
                  _checkingAccess = false;
                });
                if (!_hasVoiceAccess) {
                  unawaited(_verifyEntitlementInBackground());
                }
              },
            )
          : AnimatedBuilder(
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? AppColors.darkElevated
                              : AppColors.accentSubtle(false),
                          borderRadius: isDark
                              ? AppRadius.roundedSm
                              : AppRadius.roundedPill,
                          border: isDark
                              ? Border.all(color: AppColors.darkBorder)
                              : null,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 14,
                              color: AppColors.accent(isDark),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Draft AI • Safe',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.accent(isDark),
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
                          if (_controller.state ==
                              VoiceConnectionState.permissionDenied)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: _buildPermissionDeniedCard(isDark),
                            )
                          else if (_controller.state ==
                                  VoiceConnectionState.error &&
                              _controller.errorMessage != null)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: _buildErrorCard(isDark),
                            )
                          else if (_controller.statusNote != null &&
                              _controller.statusNote!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: _buildInfoNoteBanner(isDark),
                            ),
                          const SizedBox(height: AppSpacing.sm),
                          if (_controller.activeDraft != null &&
                              _controller.activeDraft!.hasVisibleContent) ...[
                            VoiceDraftCard(
                              draft: _controller.activeDraft!,
                              isInterpreting: _controller.isInterpretingTurn,
                              onClarifyWithText: _controller.isSessionActive
                                  ? (text) => _controller.submitUtterance(text)
                                  : null,
                              onReviewDraft: () async {
                                final draft = _controller.activeDraft;
                                if (draft == null) return;
                                if (_controller.isSessionActive) {
                                  await _controller.disconnect(
                                    clearTranscriptBuffers: false,
                                  );
                                }
                                if (!mounted) return;
                                if (widget.onReviewDraft != null) {
                                  widget.onReviewDraft!(draft);
                                } else {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (routeCtx) =>
                                          AddEditExpenseScreen(
                                            initialVoiceDraft: draft,
                                            onSaved: () {
                                              Injection.dataCache
                                                  .invalidateAfterMutation();
                                              Navigator.of(routeCtx).pop();
                                              widget.onBack();
                                            },
                                            onBack: () =>
                                                Navigator.of(routeCtx).pop(),
                                          ),
                                    ),
                                  );
                                }
                              },
                              onCancelDraft: () => _controller.cancelDraft(),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                          SizedBox(
                            height:
                                _controller.activeDraft != null &&
                                    _controller.activeDraft!.hasVisibleContent
                                ? 175
                                : 210,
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
              color: AppColors.accentSubtle(isDark),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.graphic_eq_rounded,
              size: 18,
              color: AppColors.accent(isDark),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Temporary Voice • Hindi, English & Hinglish',
                  style: AppTypography.labelLarge(isDark)
                      .copyWith(fontSize: 13),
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
                  ? AppColors.darkAccentSubtle
                  : AppColors.forestGreen.withValues(alpha: 0.14),
              labelStyle: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? AppColors.accent(isDark)
                    : AppColors.textSecondaryCol(isDark),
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
              ? AppColors.accent(isDark).withValues(alpha: 0.45)
              : AppColors.borderCol(isDark),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                key: const Key('voice_connection_badge'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: badge.color.withValues(alpha: 0.14),
                  borderRadius: isDark
                      ? AppRadius.roundedSm
                      : AppRadius.roundedPill,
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
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkCardSubtle
                      : AppColors.lightCardSubtle,
                  borderRadius: isDark
                      ? AppRadius.roundedSm
                      : AppRadius.roundedPill,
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
            isActive:
                _controller.state == VoiceConnectionState.connected ||
                _controller.state == VoiceConnectionState.listening ||
                _controller.state == VoiceConnectionState.speaking,
            isSpeaking:
                _controller.userSpeaking || _controller.assistantSpeaking,
            isMuted: _controller.isMuted,
          ),
          const SizedBox(height: 6),
          Text(
            _activitySubtitle(),
            key: const Key('voice_activity_subtitle'),
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(isDark)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  ({String label, Color color}) _statusBadgeConfig(bool isDark) {
    final activeAccent = AppColors.accent(isDark);
    final warnColor = AppColors.warningCol(isDark);
    final errColor = AppColors.negative(isDark);
    switch (_controller.state) {
      case VoiceConnectionState.idle:
        return (label: 'Ready', color: AppColors.textSecondaryCol(isDark));
      case VoiceConnectionState.checkingPermission:
        return (label: 'Checking Mic', color: warnColor);
      case VoiceConnectionState.permissionDenied:
        return (label: 'Mic Denied', color: errColor);
      case VoiceConnectionState.creatingSession:
        return (label: 'Creating Session', color: warnColor);
      case VoiceConnectionState.connecting:
        return (label: 'Connecting', color: warnColor);
      case VoiceConnectionState.connected:
        if (_controller.isInterpretingTurn) {
          return (label: 'Processing', color: warnColor);
        }
        return (
          label: _controller.isMuted ? 'Muted' : 'Connected',
          color: _controller.isMuted ? warnColor : activeAccent,
        );
      case VoiceConnectionState.listening:
        if (_controller.isInterpretingTurn) {
          return (label: 'Processing', color: warnColor);
        }
        return (
          label: _controller.isMuted ? 'Muted' : 'Listening',
          color: _controller.isMuted ? warnColor : activeAccent,
        );
      case VoiceConnectionState.speaking:
        return (
          label: 'Assistant Speaking',
          color: isDark ? AppColors.darkAccent : AppColors.evergreen,
        );
      case VoiceConnectionState.error:
        return (label: 'Connection Error', color: errColor);
      case VoiceConnectionState.disconnected:
        return (
          label: 'Disconnected',
          color: AppColors.textSecondaryCol(isDark),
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
        if (_controller.isInterpretingTurn) {
          return 'Processing speech & extracting expense draft...';
        }
        return _controller.isMuted
            ? 'Microphone muted'
            : 'Connected cleanly. Start speaking anytime.';
      case VoiceConnectionState.listening:
        if (_controller.isInterpretingTurn) {
          return 'Processing speech & extracting expense draft...';
        }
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
    final errColor = AppColors.negative(isDark);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: errColor.withValues(alpha: isDark ? 0.14 : 0.08),
        borderRadius: AppRadius.roundedMd,
        border: Border.all(color: errColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.mic_off_rounded, size: 18, color: errColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Microphone Permission Needed',
                  style: AppTypography.labelLarge(isDark)
                      .copyWith(color: AppColors.negative(isDark)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _controller.errorMessage ?? 'Allow microphone permission to start a live voice conversation.',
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
    final errColor = AppColors.negative(isDark);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: errColor.withValues(alpha: isDark ? 0.14 : 0.08),
        borderRadius: AppRadius.roundedMd,
        border: Border.all(color: errColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.wifi_off_rounded, size: 18, color: errColor),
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
    final warnColor = AppColors.warningCol(isDark);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: warnColor.withValues(alpha: isDark ? 0.14 : 0.1),
        borderRadius: AppRadius.roundedMd,
        border: Border.all(color: warnColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: warnColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _controller.statusNote!,
              style: AppTypography.bodySmall(isDark).copyWith(
                fontWeight: FontWeight.w600,
                color: isDark
                    ? AppColors.darkTextPrimary
                    : AppColors.primaryText,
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
              Text('Temporary only', style: AppTypography.bodySmall(isDark)),
              const Spacer(),
              if (_controller.isSessionActive)
                IconButton(
                  key: const Key('voice_toggle_text_input'),
                  tooltip: 'Type clarification',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  icon: Icon(
                    Icons.keyboard_alt_outlined,
                    size: 18,
                    color: _showManualInput
                        ? AppColors.accent(isDark)
                        : AppColors.textSecondaryCol(isDark),
                  ),
                  onPressed: () {
                    setState(() => _showManualInput = !_showManualInput);
                  },
                ),
              if (entries.isNotEmpty) ...[
                const SizedBox(width: 6),
                TextButton(
                  onPressed: _controller.clearTemporaryTranscripts,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Clear', style: TextStyle(fontSize: 12)),
                ),
              ],
            ],
          ),
          if (_showManualInput && _controller.isSessionActive) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('voice_utterance_input'),
                    controller: _manualUtteranceController,
                    textInputAction: TextInputAction.send,
                    decoration: const InputDecoration(
                      hintText: 'Speak or type expense / clarification...',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                    onSubmitted: (_) => _sendManualUtterance(),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  key: const Key('voice_send_utterance_button'),
                  icon: const Icon(Icons.send_rounded, size: 18),
                  onPressed: _controller.isInterpretingTurn
                      ? null
                      : _sendManualUtterance,
                ),
              ],
            ),
          ],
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
                          ? AppColors.accentSubtle(isDark)
                          : AppColors.elevatedBg(isDark);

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
                                  color: AppColors.accent(isDark),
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

  void _sendManualUtterance() {
    final text = _manualUtteranceController.text.trim();
    if (text.isEmpty) return;
    _manualUtteranceController.clear();
    unawaited(_controller.submitUtterance(text));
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
                onPressed: isConnecting ? null : () => _controller.toggleMute(),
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
                  backgroundColor: AppColors.negative(
                    Theme.of(context).brightness == Brightness.dark,
                  ),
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
