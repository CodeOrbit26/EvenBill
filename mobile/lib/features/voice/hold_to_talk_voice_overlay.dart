import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/di/injection.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import 'voice_audio_transport.dart';
import 'voice_draft_card.dart';
import 'voice_models.dart';
import 'voice_permission_service.dart';
import 'voice_repository.dart';
import 'voice_session_controller.dart';
import 'voice_waveform.dart';

/// Compact contextual voice overlay supporting Hold-to-Talk as primary interaction
/// alongside an accessible Tap-to-Start / Tap-to-Stop control, without replacing
/// the current screen with a full-screen voice page.
class HoldToTalkVoiceOverlay extends StatefulWidget {
  final VoiceSessionController controller;
  final VoidCallback onClose;
  final ValueChanged<VoiceExpenseDraft>? onReviewExpenseDraft;
  final ValueChanged<VoiceSettlementProposal>? onReviewSettlement;
  final ValueChanged<String>? onSuggestedRoute;

  const HoldToTalkVoiceOverlay({
    super.key,
    required this.controller,
    required this.onClose,
    this.onReviewExpenseDraft,
    this.onReviewSettlement,
    this.onSuggestedRoute,
  });

  /// Convenience factory using shared production dependencies.
  static VoiceSessionController createDefaultController() {
    return VoiceSessionController(
      repository: ApiVoiceSessionRepository(apiClient: Injection.apiClient),
      permissionService: DeviceVoicePermissionService(),
      transport: FlutterWebRtcVoiceTransport(),
    );
  }

  @override
  State<HoldToTalkVoiceOverlay> createState() => _HoldToTalkVoiceOverlayState();
}

class _HoldToTalkVoiceOverlayState extends State<HoldToTalkVoiceOverlay>
    with WidgetsBindingObserver {
  final TextEditingController _textController = TextEditingController();
  bool _showTextComposer = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.handleAppLifecycleState(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _textController.dispose();
    super.dispose();
  }

  ({String label, Color color}) _statusConfig(bool isDark) {
    final c = widget.controller;
    final activeAccent = AppColors.accent(isDark);
    final warnColor = AppColors.warningCol(isDark);
    final errColor = AppColors.negative(isDark);
    switch (c.state) {
      case VoiceConnectionState.idle:
        return (
          label: 'Hold Mic to Talk',
          color: AppColors.textSecondaryCol(isDark),
        );
      case VoiceConnectionState.checkingPermission:
        return (label: 'Checking Mic', color: warnColor);
      case VoiceConnectionState.permissionDenied:
        return (label: 'Mic Denied', color: errColor);
      case VoiceConnectionState.creatingSession:
        return (label: 'Starting Session', color: warnColor);
      case VoiceConnectionState.connecting:
        return (label: 'Connecting', color: warnColor);
      case VoiceConnectionState.connected:
        if (c.isInterpretingTurn) {
          return (label: 'Processing', color: warnColor);
        }
        return (
          label: c.isMuted ? 'Hold Mic for Next Turn' : 'Connected',
          color: activeAccent,
        );
      case VoiceConnectionState.listening:
        if (c.isInterpretingTurn) {
          return (label: 'Processing', color: warnColor);
        }
        return (
          label: c.isMuted ? 'Hold Mic for Next Turn' : 'Listening',
          color: activeAccent,
        );
      case VoiceConnectionState.speaking:
        return (
          label: 'Assistant Speaking',
          color: isDark ? AppColors.darkAccent : AppColors.evergreen,
        );
      case VoiceConnectionState.error:
        return (label: 'Error', color: errColor);
      case VoiceConnectionState.disconnected:
        return (
          label: 'Session Ended',
          color: AppColors.textSecondaryCol(isDark),
        );
    }
  }

  String _subtitleText() {
    final c = widget.controller;
    switch (c.state) {
      case VoiceConnectionState.idle:
        return 'Press and hold the mic button to speak, or tap Start Voice below.';
      case VoiceConnectionState.checkingPermission:
        return 'Requesting microphone permission...';
      case VoiceConnectionState.permissionDenied:
        return c.errorMessage ?? 'Microphone permission is required.';
      case VoiceConnectionState.creatingSession:
        return 'Preparing secure voice session...';
      case VoiceConnectionState.connecting:
        return 'Connecting encrypted audio...';
      case VoiceConnectionState.connected:
      case VoiceConnectionState.listening:
        if (c.isInterpretingTurn) {
          return 'Understanding your request...';
        }
        if (c.isHoldingToTalk && !c.isMuted) {
          return 'Listening... release when finished speaking.';
        }
        if (c.isMuted) {
          return 'Mic paused. Hold to speak again or review below.';
        }
        return c.userSpeaking
            ? 'Hearing you clearly...'
            : 'Listening in Hindi, English & Hinglish...';
      case VoiceConnectionState.speaking:
        return 'EvenBill Voice is responding...';
      case VoiceConnectionState.error:
        return c.errorMessage ?? 'Could not connect. Tap Retry below.';
      case VoiceConnectionState.disconnected:
        return 'Voice session closed cleanly.';
    }
  }

  Future<void> _submitTypedUtterance() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _textController.clear();
    if (!widget.controller.isSessionActive) {
      await widget.controller.startSession();
      if (!mounted) return;
    }
    if (widget.controller.isSessionActive) {
      await widget.controller.submitUtterance(text);
    }
  }

  Future<void> _closeAndCleanup() async {
    await widget.controller.disconnect(clearTranscriptBuffers: true);
    if (mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final maxHeight = MediaQuery.of(context).size.height * 0.72;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final badge = _statusConfig(isDark);
        final isAudioLive =
            (c.state == VoiceConnectionState.connected ||
                c.state == VoiceConnectionState.listening ||
                c.state == VoiceConnectionState.speaking) &&
            !c.isMuted;
        final lastUserTurn = c.transcripts
            .where((t) => t.speaker == VoiceSpeaker.user)
            .lastOrNull;
        final lastAssistantTurn = c.transcripts
            .where((t) => t.speaker == VoiceSpeaker.assistant)
            .lastOrNull;

        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Material(
              elevation: isDark ? 0 : 10,
              shadowColor: isDark
                  ? Colors.transparent
                  : Colors.black.withValues(alpha: 0.28),
              borderRadius: isDark
                  ? AppRadius.roundedLg
                  : BorderRadius.circular(22),
              color: isDark ? AppColors.darkCard : Colors.white,
              child: Container(
                constraints: BoxConstraints(maxHeight: maxHeight),
                decoration: BoxDecoration(
                  borderRadius: isDark
                      ? AppRadius.roundedLg
                      : BorderRadius.circular(22),
                  border: Border.all(
                    color: c.isHoldingToTalk
                        ? accent.withValues(alpha: 0.65)
                        : (isDark
                              ? AppColors.darkBorder
                              : AppColors.lightBorder),
                    width: c.isHoldingToTalk ? 1.5 : 1,
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Compact Header
                    Row(
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.graphic_eq_rounded,
                            size: 17,
                            color: accent,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'EvenBill Voice',
                                style: AppTypography.titleSmall(isDark)
                                    .copyWith(fontWeight: FontWeight.w800),
                              ),
                              Text(
                                'Draft AI · Never saves without confirmation',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.bodySmall(isDark)
                                    .copyWith(fontSize: 10.5),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          key: const Key('voice_overlay_status_badge'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkElevated
                                : badge.color.withValues(alpha: 0.14),
                            borderRadius: isDark
                                ? AppRadius.roundedSm
                                : AppRadius.roundedPill,
                            border: isDark
                                ? Border.all(color: AppColors.darkBorder)
                                : null,
                          ),
                          child: Text(
                            badge.label,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: badge.color,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          key: const Key('voice_overlay_close_button'),
                          icon: const Icon(Icons.close_rounded, size: 20),
                          tooltip: 'Close voice overlay',
                          visualDensity: VisualDensity.compact,
                          onPressed: _closeAndCleanup,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    // Scrollable contextual results & waveform
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Waveform & Status Line
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? AppColors.darkCardSubtle
                                    : AppColors.lightCardSubtle,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                children: [
                                  VoiceWaveform(
                                    bars: c.waveformBars,
                                    isActive: isAudioLive,
                                    isSpeaking:
                                        c.userSpeaking || c.assistantSpeaking,
                                    isMuted: c.isMuted,
                                    height: 32,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    _subtitleText(),
                                    key: const Key('voice_activity_subtitle'),
                                    textAlign: TextAlign.center,
                                    style: AppTypography.bodySmall(isDark)
                                        .copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ),

                            if (c.statusNote != null &&
                                c.statusNote!.trim().isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                c.statusNote!,
                                style: AppTypography.bodySmall(isDark).copyWith(
                                  color: AppColors.warningAmber,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],

                            // Latest recognized utterance + assistant reply
                            if (lastUserTurn != null) ...[
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  'You: "${lastUserTurn.text}"',
                                  style: AppTypography.bodySmall(isDark)
                                      .copyWith(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                            if (lastAssistantTurn != null &&
                                lastAssistantTurn.text.trim().isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                lastAssistantTurn.text,
                                style: AppTypography.bodyMedium(isDark)
                                    .copyWith(fontSize: 13),
                              ),
                            ],

                            // Expense Draft Card
                            if (c.activeDraft != null &&
                                c.activeDraft!.hasVisibleContent) ...[
                              const SizedBox(height: 10),
                              VoiceDraftCard(
                                draft: c.activeDraft!,
                                isInterpreting: c.isInterpretingTurn,
                                onClarifyWithText: (txt) =>
                                    c.submitUtterance(txt),
                                onReviewDraft:
                                    widget.onReviewExpenseDraft != null
                                    ? () {
                                        final d = c.activeDraft!;
                                        c.disconnect(
                                          clearTranscriptBuffers: false,
                                        );
                                        widget.onReviewExpenseDraft!(d);
                                      }
                                    : null,
                                onCancelDraft: () => c.cancelDraft(),
                              ),
                            ],

                            // Settlement Proposal Card
                            if (c.activeSettlementProposal != null) ...[
                              const SizedBox(height: 10),
                              _buildSettlementProposalCard(
                                c.activeSettlementProposal!,
                                isDark,
                                accent,
                              ),
                            ],

                            // Read-only Query Result Card
                            if (c.activeQueryResult != null) ...[
                              const SizedBox(height: 10),
                              _buildQueryResultCard(
                                c.activeQueryResult!,
                                isDark,
                                accent,
                              ),
                            ],

                            // Permission Denied / Error recovery
                            if (c.state ==
                                    VoiceConnectionState.permissionDenied ||
                                c.state == VoiceConnectionState.error) ...[
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                children: [
                                  ElevatedButton.icon(
                                    onPressed: () => c.retry(),
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('Try Again'),
                                  ),
                                  if (c.isPermissionPermanentlyDenied)
                                    OutlinedButton.icon(
                                      onPressed: () => c.openAppSettings(),
                                      icon: const Icon(
                                        Icons.settings_outlined,
                                        size: 16,
                                      ),
                                      label: const Text('Open Settings'),
                                    ),
                                ],
                              ),
                            ],

                            if (_showTextComposer) ...[
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      key: const Key(
                                        'voice_text_fallback_field',
                                      ),
                                      controller: _textController,
                                      textInputAction: TextInputAction.send,
                                      onSubmitted: (_) =>
                                          _submitTypedUtterance(),
                                      decoration: const InputDecoration(
                                        isDense: true,
                                        hintText: 'Ask or clarify by typing...',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  IconButton(
                                    icon: Icon(
                                      Icons.send_rounded,
                                      color: accent,
                                    ),
                                    onPressed: _submitTypedUtterance,
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Controls: Language, Hold-to-Talk button, Accessible Tap-to-Start/Stop
                    Row(
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: c.canChangeLanguage
                              ? () async {
                                  final selected =
                                      await showEvenBillOptionsSheet<
                                        VoiceLanguage
                                      >(
                                        context: context,
                                        title: 'Voice Language',
                                        icon: Icons.translate_rounded,
                                        selectedValue: c.selectedLanguage,
                                        options: VoiceLanguage.values
                                            .map(
                                              (lang) =>
                                                  EvenBillSheetOption<
                                                    VoiceLanguage
                                                  >(
                                                    value: lang,
                                                    label: lang.shortLabel,
                                                    subtitle: lang.description,
                                                  ),
                                            )
                                            .toList(),
                                      );
                                  if (selected != null) {
                                    c.setLanguage(selected);
                                  }
                                }
                              : null,
                          child: Semantics(
                            label: 'Voice Language',
                            button: true,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isDark
                                      ? AppColors.darkBorder
                                      : AppColors.lightBorder,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    c.selectedLanguage.shortLabel,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 16,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Semantics(
                            label: 'Hold to talk button. Press and hold to speak, release to process.',
                            button: true,
                            child: RawGestureDetector(
                              gestures: <Type, GestureRecognizerFactory>{
                                LongPressGestureRecognizer:
                                    GestureRecognizerFactoryWithHandlers<
                                      LongPressGestureRecognizer
                                    >(
                                      () => LongPressGestureRecognizer(
                                        duration: const Duration(
                                          milliseconds: 180,
                                        ),
                                      ),
                                      (instance) {
                                        instance.onLongPressStart = (_) {
                                          HapticFeedback.mediumImpact();
                                          c.beginHoldToTalk();
                                        };
                                        instance.onLongPressEnd = (_) =>
                                            c.endHoldToTalk();
                                        instance.onLongPressCancel = () =>
                                            c.cancelHoldToTalk();
                                      },
                                    ),
                              },
                              child: Container(
                                key: const Key('voice_hold_to_talk_button'),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 11,
                                  horizontal: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: c.isHoldingToTalk
                                      ? AppColors.negative(isDark)
                                      : accent,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      c.isHoldingToTalk
                                          ? Icons.mic_rounded
                                          : Icons.mic_none_rounded,
                                      size: 18,
                                      color: c.isHoldingToTalk
                                          ? Colors.white
                                          : AppColors.onAccent(isDark),
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        c.isHoldingToTalk
                                            ? 'Release to Send'
                                            : 'Hold to Talk',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                          color: c.isHoldingToTalk
                                              ? Colors.white
                                              : AppColors.onAccent(isDark),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        // Accessible Tap-to-Start / Tap-to-Stop Toggle
                        IconButton(
                          key: Key(
                            c.isSessionActive && !c.isMuted
                                ? 'voice_stop_button'
                                : 'voice_start_button',
                          ),
                          tooltip: c.isSessionActive && !c.isMuted
                              ? 'Stop Listening'
                              : 'Start Voice (Tap Mode)',
                          icon: Icon(
                            c.isSessionActive && !c.isMuted
                                ? Icons.stop_circle_outlined
                                : Icons.play_circle_outline_rounded,
                            color: c.isSessionActive && !c.isMuted
                                ? AppColors.negative(isDark)
                                : accent,
                          ),
                          onPressed: () {
                            if (!c.isSessionActive) {
                              c.startSession();
                            } else if (c.isMuted) {
                              c.toggleMute();
                            } else {
                              c.endHoldToTalk();
                              c.toggleMute();
                            }
                          },
                        ),
                        IconButton(
                          tooltip: 'Type command',
                          icon: Icon(
                            _showTextComposer
                                ? Icons.keyboard_hide_outlined
                                : Icons.keyboard_outlined,
                            size: 20,
                          ),
                          onPressed: () => setState(
                            () => _showTextComposer = !_showTextComposer,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSettlementProposalCard(
    VoiceSettlementProposal proposal,
    bool isDark,
    Color accent,
  ) {
    final amtStr = CurrencyConstants.formatAmount(
      proposal.amount,
      proposal.currency,
    );
    return Container(
      key: const Key('voice_settlement_proposal_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCardSubtle : AppColors.lightCardSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.handshake_rounded, size: 18, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Settlement Proposal',
                  style: AppTypography.labelLarge(isDark),
                ),
              ),
              Text(
                amtStr,
                style: AppTypography.titleMedium(isDark)
                    .copyWith(fontWeight: FontWeight.w800, color: accent),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Pay ${proposal.recipientName}${proposal.group != null ? ' • ${proposal.group!.name}' : ''}',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          if (proposal.note != null && proposal.note!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(proposal.note!, style: AppTypography.bodySmall(isDark)),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => widget.controller.cancelDraft(),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  key: const Key('voice_review_settlement_button'),
                  onPressed: () {
                    unawaited(
                      widget.controller.disconnect(
                        clearTranscriptBuffers: false,
                      ),
                    );
                    widget.onReviewSettlement?.call(proposal);
                  },
                  child: const Text('Review & Confirm'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQueryResultCard(
    VoiceQueryResult result,
    bool isDark,
    Color accent,
  ) {
    return Container(
      key: const Key('voice_query_result_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCardSubtle : AppColors.lightCardSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.insights_rounded, size: 17, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  result.headline,
                  style: AppTypography.labelLarge(isDark),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(result.summary, style: const TextStyle(fontSize: 13)),
          if (result.highlights.isNotEmpty) ...[
            const SizedBox(height: 6),
            ...result.highlights.map(
              (line) => Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('• $line', style: AppTypography.bodySmall(isDark)),
              ),
            ),
          ],
          if (result.suggestedRoute != null &&
              result.suggestedRoute != 'NONE' &&
              widget.onSuggestedRoute != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () =>
                    widget.onSuggestedRoute!(result.suggestedRoute!),
                icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                label: Text(
                  result.suggestedRoute == 'GROUPS'
                      ? 'Open Groups'
                      : result.suggestedRoute == 'SETTLE_UP'
                      ? 'Open Settle Up'
                      : 'View Recent Expenses',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
