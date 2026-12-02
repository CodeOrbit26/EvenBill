import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/buttons/action_pill.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/inputs/currency_amount_field.dart';
import '../../core/widgets/inputs/currency_picker_sheet.dart';
import '../../core/widgets/inputs/app_text_field.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/di/injection.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/user_model.dart';
import '../../core/utils/identity_utils.dart';

class RecordSettlementScreen extends StatefulWidget {
  final FriendModel? preselectedFriend;
  final String? preselectedRecipientId;
  final String? preselectedRecipientName;
  final double? preselectedAmount;
  final String? preselectedCurrency;
  final String? preselectedGroupId;
  final VoidCallback onSettled;
  final VoidCallback onBack;

  const RecordSettlementScreen({
    super.key,
    this.preselectedFriend,
    this.preselectedRecipientId,
    this.preselectedRecipientName,
    this.preselectedAmount,
    this.preselectedCurrency,
    this.preselectedGroupId,
    required this.onSettled,
    required this.onBack,
  });

  @override
  State<RecordSettlementScreen> createState() => _RecordSettlementScreenState();
}

class _RecordSettlementScreenState extends State<RecordSettlementScreen> {
  final _amountController = TextEditingController();
  final _referenceController = TextEditingController();
  final _notesController = TextEditingController();

  String? _currentUserId;
  String? _recipientId;
  String _recipientName = 'Member';
  String _currency = CurrencyConstants.defaultCurrency;
  String _paymentMethod = 'UPI'; // UPI, CASH, BANK_TRANSFER
  bool _isYouPaying = true;
  bool _isLoadingPartners = true;
  bool _isRefreshingPartners = false;
  bool _isSubmitting = false;
  String? _partnersError;

  List<FriendModel> _partners = [];
  final List<String> _methods = ['UPI', 'CASH', 'BANK_TRANSFER'];

  static List<FriendModel> _filterEligiblePartners(
    List<FriendModel> source, {
    String? currentUserId,
  }) {
    final seenIds = <String>{};
    final result = <FriendModel>[];
    for (final p in source) {
      final cleanId = p.id.trim();
      final lowerEmail = p.email.trim().toLowerCase();
      if (cleanId.isEmpty ||
          cleanId == currentUserId ||
          isPlaceholderUserId(cleanId) ||
          seenIds.contains(cleanId) ||
          lowerEmail.endsWith('@member.evenbill.local') ||
          lowerEmail.endsWith('@anonymized.evenbill.app')) {
        continue;
      }
      seenIds.add(cleanId);
      result.add(p);
    }
    return result;
  }

  @override
  void initState() {
    super.initState();
    _currentUserId = Injection.dataCache.cachedProfile?.id;

    if (widget.preselectedFriend != null) {
      _recipientId = widget.preselectedFriend!.id;
      _recipientName = widget.preselectedFriend!.name;
      _currency = CurrencyConstants.normalize(
        widget.preselectedFriend!.currency,
      );
      final decimals = CurrencyConstants.decimalsFor(_currency);
      _amountController.text = widget.preselectedFriend!.netBalance
          .abs()
          .toStringAsFixed(decimals);
      _isYouPaying = widget.preselectedFriend!.netBalance < 0;
    } else if (widget.preselectedRecipientId != null) {
      _recipientId = widget.preselectedRecipientId;
      _recipientName = widget.preselectedRecipientName ?? 'Member';
      _currency = Injection.currencyPreference.resolveSync(
        explicitOverride: widget.preselectedCurrency,
      );
      final decimals = CurrencyConstants.decimalsFor(_currency);
      if (widget.preselectedAmount != null && widget.preselectedAmount! > 0) {
        _amountController.text = widget.preselectedAmount!.toStringAsFixed(
          decimals,
        );
      } else {
        _amountController.text = decimals == 0 ? '500' : '500.00';
      }
    } else {
      _currency = Injection.currencyPreference.resolveSync(
        explicitOverride: widget.preselectedCurrency,
      );
      final decimals = CurrencyConstants.decimalsFor(_currency);
      _amountController.text = decimals == 0 ? '500' : '500.00';
    }

    // Hydrate cached eligible partners synchronously so first paint is immediate.
    final cachedScopePartners = Injection.dataCache.cachedSettlementPartners(
      groupId: widget.preselectedGroupId,
    );
    final cachedFallback = widget.preselectedGroupId == null
        ? Injection.dataCache.cachedFriends
        : null;
    final cachedSource = cachedScopePartners ?? cachedFallback;
    if (cachedSource != null) {
      _partners = _filterEligiblePartners(
        cachedSource,
        currentUserId: _currentUserId,
      );
      _isLoadingPartners = false;
      if (_recipientId == null && _partners.isNotEmpty) {
        _recipientId = _partners.first.id;
        _recipientName = _partners.first.name;
      }
    }

    _loadPartners();
  }

  Future<UserModel?> _resolveUserOnce() async {
    final inMemory = Injection.dataCache.cachedProfile;
    if (inMemory != null && inMemory.id.trim().isNotEmpty) {
      return inMemory;
    }
    final cached = await Injection.tokenStorage.getCachedUser();
    if (cached != null && cached.id.trim().isNotEmpty) {
      return cached;
    }
    try {
      return await Injection.authRepository.getMe().timeout(
        const Duration(seconds: 12),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadPartners({bool forceRefresh = false}) async {
    final hasDisplayedPartners = _partners.isNotEmpty;
    if (mounted) {
      setState(() {
        _partnersError = null;
        if (hasDisplayedPartners) {
          _isRefreshingPartners = true;
          _isLoadingPartners = false;
        } else {
          _isLoadingPartners = true;
          _isRefreshingPartners = false;
        }
      });
    }

    try {
      final results = await Future.wait<dynamic>([
        _resolveUserOnce(),
        Injection.settlementRepository
            .listEligiblePartners(groupId: widget.preselectedGroupId)
            .timeout(const Duration(seconds: 18)),
      ]);
      final resolvedUser = results[0] as UserModel?;
      final fetchedPartners = results[1] as List<FriendModel>;
      final currentUserId = resolvedUser?.id ?? _currentUserId;

      final preferredCurrency = await Injection.currencyPreference.load(
        user: resolvedUser,
      );
      final eligible = _filterEligiblePartners(
        fetchedPartners,
        currentUserId: currentUserId,
      );

      if (!mounted) return;
      setState(() {
        _currentUserId = currentUserId;
        if (widget.preselectedFriend == null &&
            (widget.preselectedCurrency == null ||
                widget.preselectedCurrency!.isEmpty)) {
          _currency = preferredCurrency;
        }
        _partners = eligible;
        _partnersError = null;
        _isLoadingPartners = false;
        _isRefreshingPartners = false;
        if (_recipientId == null && eligible.isNotEmpty) {
          _recipientId = eligible.first.id;
          _recipientName = eligible.first.name;
        } else if (_recipientId != null &&
            widget.preselectedRecipientId == null &&
            widget.preselectedFriend == null &&
            eligible.isNotEmpty &&
            !eligible.any((f) => f.id == _recipientId)) {
          _recipientId = eligible.first.id;
          _recipientName = eligible.first.name;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingPartners = false;
        _isRefreshingPartners = false;
        _partnersError = 'Unable to load settlement members right now. Check your connection and try again.';
      });
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _referenceController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _addQuickAmount(double delta) {
    final current = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final updated = current + delta;
    setState(() {
      _amountController.text = updated.toStringAsFixed(2);
    });
  }

  Future<void> _handleRecord() async {
    final amtText = _amountController.text.trim();
    if (amtText.isEmpty ||
        double.tryParse(amtText) == null ||
        double.parse(amtText) <= 0) {
      AppSnackbar.showError(context, 'Please enter a valid settlement amount');
      return;
    }

    if (_recipientId == null) {
      AppSnackbar.showError(
        context,
        'No settlement partner found — add a member to a group first',
      );
      return;
    }

    final amount = double.parse(amtText);
    final bool reverseDirection = !_isYouPaying && _currentUserId != null;
    final String? payerId = reverseDirection ? _recipientId! : null;
    final String recipientId = reverseDirection
        ? _currentUserId!
        : _recipientId!;

    setState(() => _isSubmitting = true);

    try {
      await Injection.settlementRepository.recordSettlement(
        groupId: widget.preselectedGroupId,
        payerId: payerId,
        recipientId: recipientId,
        amount: amount,
        currency: _currency,
        paymentMethod: _paymentMethod,
        transactionReference: _referenceController.text.trim(),
        notes: _notesController.text.trim(),
      );

      if (mounted) {
        Injection.dataCache.invalidateAfterMutation();
        AppSnackbar.showSuccess(
          context,
          'Settlement of $_currency $amtText with $_recipientName recorded! Debt balances cleared.',
        );
        widget.onSettled();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        AppSnackbar.showError(context, 'Failed to record settlement: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final currencySign = AmountDisplay.getCurrencySymbol(_currency);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: widget.onBack,
        ),
        title: const Text('Record Settlement'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: AppSpacing.screenPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Direction Switcher (You pay vs You received)
              Container(
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkCard : Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isDark
                        ? AppColors.darkBorder
                        : AppColors.lightBorder,
                  ),
                  boxShadow: [
                    if (!isDark)
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.04),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                  ],
                ),
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _isYouPaying = true),
                        borderRadius: BorderRadius.circular(12),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 8,
                          ),
                          decoration: BoxDecoration(
                            color: _isYouPaying
                                ? (isDark
                                      ? AppColors.darkAccentSubtle
                                      : AppColors.forestGreen.withValues(
                                          alpha: 0.12,
                                        ))
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: _isYouPaying
                                  ? AppColors.accent(isDark)
                                  : Colors.transparent,
                              width: 1.5,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.arrow_outward_rounded,
                                size: 16,
                                color: _isYouPaying
                                    ? AppColors.accent(isDark)
                                    : AppColors.textMutedCol(isDark),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'You paid $_recipientName',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: _isYouPaying
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    fontSize: 12,
                                    color: _isYouPaying
                                        ? AppColors.accent(isDark)
                                        : AppColors.textPrimaryCol(isDark),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _isYouPaying = false),
                        borderRadius: BorderRadius.circular(12),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 8,
                          ),
                          decoration: BoxDecoration(
                            color: !_isYouPaying
                                ? (isDark
                                      ? AppColors.darkAccentSubtle
                                      : AppColors.forestGreen.withValues(
                                          alpha: 0.12,
                                        ))
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: !_isYouPaying
                                  ? AppColors.accent(isDark)
                                  : Colors.transparent,
                              width: 1.5,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.arrow_downward_rounded,
                                size: 16,
                                color: !_isYouPaying
                                    ? AppColors.accent(isDark)
                                    : AppColors.textMutedCol(isDark),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  '$_recipientName paid You',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: !_isYouPaying
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    fontSize: 12,
                                    color: !_isYouPaying
                                        ? AppColors.accent(isDark)
                                        : AppColors.textPrimaryCol(isDark),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),

              // Large Amount Field
              CurrencyAmountField(
                controller: _amountController,
                currency: _currency,
                onCurrencyTap: () {
                  showCurrencyPickerSheet(
                    context: context,
                    selectedCurrency: _currency,
                    title: 'Select Settlement Currency',
                    badgeText: 'Preserved on record',
                    onSelected: (selected) {
                      setState(() => _currency = selected.code);
                    },
                  );
                },
              ),
              const SizedBox(height: AppSpacing.xs),

              // Quick Amount Increment Chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ActionChip(
                      label: Text('+$currencySign 100'),
                      onPressed: () => _addQuickAmount(100),
                    ),
                    const SizedBox(width: 6),
                    ActionChip(
                      label: Text('+$currencySign 500'),
                      onPressed: () => _addQuickAmount(500),
                    ),
                    const SizedBox(width: 6),
                    ActionChip(
                      label: Text('+$currencySign 1,000'),
                      onPressed: () => _addQuickAmount(1000),
                    ),
                    const SizedBox(width: 6),
                    ActionChip(
                      label: Text('+$currencySign 2,000'),
                      onPressed: () => _addQuickAmount(2000),
                    ),
                    const SizedBox(width: 6),
                    ActionChip(
                      avatar: const Icon(Icons.refresh_rounded, size: 14),
                      label: const Text('Clear'),
                      onPressed: () =>
                          setState(() => _amountController.text = '0.00'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),

              // Settlement Partner Selector
              Row(
                children: [
                  Text(
                    'Settlement Partner',
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontSize: 13),
                  ),
                  if (_isRefreshingPartners && _partners.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.xxs),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkSurface
                      : AppColors.lightSurface,
                  borderRadius: AppRadius.roundedMd,
                  border: Border.all(
                    color: isDark
                        ? AppColors.darkBorder
                        : AppColors.lightBorder,
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String?>(
                    isExpanded: true,
                    value:
                        (_recipientId != null &&
                            (_partners.any((f) => f.id == _recipientId) ||
                                widget.preselectedRecipientId != null ||
                                widget.preselectedFriend != null))
                        ? _recipientId
                        : null,
                    hint: Text(
                      _isLoadingPartners
                          ? 'Loading members...'
                          : (_partnersError != null && _partners.isEmpty
                                ? 'Could not load members'
                                : (_partners.isEmpty
                                      ? 'No members available yet'
                                      : _recipientName)),
                    ),
                    items: [
                      if (_recipientId != null &&
                          !_partners.any((f) => f.id == _recipientId))
                        DropdownMenuItem<String?>(
                          value: _recipientId,
                          child: Text(_recipientName),
                        ),
                      ..._partners.map(
                        (f) => DropdownMenuItem<String?>(
                          value: f.id,
                          child: Text(f.name),
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        final found = _partners.firstWhere(
                          (f) => f.id == val,
                          orElse: () => FriendModel(
                            id: val,
                            name: _recipientName,
                            email: '',
                            netBalance: 0,
                          ),
                        );
                        setState(() {
                          _recipientId = val;
                          _recipientName = found.name;
                        });
                      }
                    },
                  ),
                ),
              ),
              if (_partnersError != null &&
                  _partners.isEmpty &&
                  _recipientId == null) ...[
                const SizedBox(height: AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.negative(isDark).withValues(alpha: 0.08),
                    borderRadius: AppRadius.roundedMd,
                    border: Border.all(
                      color: AppColors.negative(isDark).withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: AppColors.negative(isDark),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _partnersError!,
                          style: AppTypography.bodyMedium(isDark)
                              .copyWith(fontSize: 12),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => _loadPartners(forceRefresh: true),
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ] else if (_partnersError != null && _partners.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xxs),
                Row(
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 14,
                      color: AppColors.warningCol(isDark),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Showing saved members. Refresh failed.',
                        style: AppTypography.bodyMedium(isDark)
                            .copyWith(fontSize: 11.5),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _loadPartners(forceRefresh: true),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 28),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ] else if (!_isLoadingPartners &&
                  _partners.isEmpty &&
                  _recipientId == null) ...[
                const SizedBox(height: AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warningCol(isDark).withValues(alpha: 0.12),
                    borderRadius: AppRadius.roundedMd,
                    border: Border.all(
                      color: AppColors.warningCol(isDark)
                          .withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.group_add_outlined,
                        size: 18,
                        color: AppColors.warningCol(isDark),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Your groups currently have no other members. Open a group and tap "+ Add Member" to add someone before recording a settlement.',
                          style: AppTypography.bodyMedium(isDark)
                              .copyWith(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),

              // Payment Method Chooser with Icons
              Text(
                'Payment Method',
                style: AppTypography.labelLarge(isDark).copyWith(fontSize: 13),
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _methods.map((m) {
                  final isSelected = _paymentMethod == m;
                  return ActionPill(
                    label: m,
                    isSelected: isSelected,
                    onTap: () => setState(() => _paymentMethod = m),
                  );
                }).toList(),
              ),
              const SizedBox(height: AppSpacing.md),

              // Transaction Reference (e.g. UPI Ref / Bank Transfer ID)
              AppTextField(
                label: 'Payment Reference (Optional)',
                hintText: 'e.g. UPI Ref / Bank Transfer ID',
                controller: _referenceController,
                prefixIcon: Icons.receipt_long_outlined,
              ),
              const SizedBox(height: AppSpacing.md),

              AppTextField(
                label: 'Notes',
                hintText: 'e.g. Cleared ski trip balance',
                controller: _notesController,
                maxLines: 2,
              ),
              const SizedBox(height: AppSpacing.xl),

              PrimaryButton(
                label: _isSubmitting
                    ? 'Recording Settlement...'
                    : 'Record Settlement',
                icon: Icons.check_circle_outline_rounded,
                onPressed: _isSubmitting ? () {} : _handleRecord,
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }
}
