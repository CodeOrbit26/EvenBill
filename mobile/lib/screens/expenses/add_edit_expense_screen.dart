import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/buttons/action_pill.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/inputs/app_text_field.dart';
import '../../core/widgets/inputs/currency_amount_field.dart';
import '../../core/widgets/inputs/currency_picker_sheet.dart';
import '../../core/widgets/financial/category_icon.dart';
import '../../core/widgets/financial/amount_display.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/di/injection.dart';
import '../../core/network/api_client.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/group_model.dart';
import '../../core/models/friend_model.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/user_model.dart';
import '../../core/utils/identity_utils.dart';
import '../../features/voice/voice_models.dart';
import '../groups/create_group_bottom_sheet.dart';
import 'receipt_review_modal.dart';
import 'split_preset_picker_modal.dart';
import '../bank/bank_import_sheet.dart';
import '../subscription/pro_paywall_screen.dart';

class AddEditExpenseScreen extends StatefulWidget {
  final ExpenseModel? initialExpense;
  final VoiceExpenseDraft? initialVoiceDraft;
  final String? preselectedGroupId;
  final String? preselectedCurrency;
  final VoidCallback onSaved;
  final VoidCallback onBack;

  const AddEditExpenseScreen({
    super.key,
    this.initialExpense,
    this.initialVoiceDraft,
    this.preselectedGroupId,
    this.preselectedCurrency,
    required this.onSaved,
    required this.onBack,
  });

  @override
  State<AddEditExpenseScreen> createState() => _AddEditExpenseScreenState();
}

class _AddEditExpenseScreenState extends State<AddEditExpenseScreen> {
  final _amountController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _notesController = TextEditingController();

  String _selectedCurrency = CurrencyConstants.defaultCurrency;
  String _selectedCategory = 'FOOD';
  String? _selectedGroupId; // null means Direct Expense (No Group)
  UserModel? _currentUser;
  String _paidByUserId = '';
  String _paidByName = 'You';
  bool _hasExplicitPayerSelection = false;
  bool _isLoadingContext = true;
  bool _hasManualCurrencySelection = false;
  String? _contextLoadError;
  String? _blockingFetchError;
  String _splitType =
      'EQUAL'; // EQUAL, EXACT, PERCENTAGE, SHARES, ADJUSTMENT, ITEMIZED
  bool _isSubmitting = false;
  bool _isDirty = false;
  bool _appliedVoiceSplits = false;
  EntitlementModel? _entitlement;

  List<GroupModel> _groups = [];
  List<FriendModel> _friends = [];
  List<Map<String, String>> _availableParticipants =
      []; // [ {'id': ..., 'name': ...} ]
  Set<String> _selectedParticipantIds = {};

  // Custom Split Controllers
  final Map<String, TextEditingController> _exactControllers = {};
  final Map<String, TextEditingController> _percentControllers = {};
  final Map<String, TextEditingController> _sharesControllers = {};
  final Map<String, TextEditingController> _adjustmentControllers = {};

  // Itemized line items
  final List<Map<String, dynamic>> _itemizedItems = [];
  final _taxController = TextEditingController(text: '0');
  final _tipController = TextEditingController(text: '0');

  final List<String> _categories = [
    'FOOD',
    'GROCERIES',
    'TRAVEL',
    'HOME',
    'UTILITIES',
    'ENTERTAINMENT',
    'GENERAL',
  ];

  @override
  void initState() {
    super.initState();
    _selectedCurrency = Injection.currencyPreference.resolveSync(
      explicitOverride: widget.preselectedCurrency,
    );
    _hasManualCurrencySelection =
        widget.preselectedCurrency != null &&
        widget.preselectedCurrency!.trim().isNotEmpty;
    _amountController.addListener(_markDirty);
    _descriptionController.addListener(_markDirty);
    _notesController.addListener(_markDirty);

    _selectedGroupId =
        widget.preselectedGroupId ??
        widget.initialExpense?.groupId ??
        widget.initialVoiceDraft?.group?.groupId;

    if (widget.initialExpense != null) {
      final exp = widget.initialExpense!;
      final decimals = CurrencyConstants.decimalsFor(exp.currency);
      _amountController.text = exp.totalAmount.toStringAsFixed(decimals);
      _descriptionController.text = exp.description;
      _selectedCurrency = CurrencyConstants.normalize(exp.currency);
      _selectedCategory = exp.category.toUpperCase();
      _selectedGroupId = exp.groupId;
      _splitType = exp.splitType.toUpperCase();
      _notesController.text = exp.notes ?? '';

      if (exp.payers.isNotEmpty) {
        _paidByUserId = exp.payers.first.userId;
        _paidByName = exp.payers.first.fullName;
        _hasExplicitPayerSelection = !isPlaceholderUserId(_paidByUserId);
      }
    } else if (widget.initialVoiceDraft != null) {
      final draft = widget.initialVoiceDraft!;
      final normalizedCurr = CurrencyConstants.normalize(draft.currency);
      _selectedCurrency = normalizedCurr;
      _hasManualCurrencySelection = true;
      if (draft.amount != null && draft.amount! > 0) {
        final decimals = CurrencyConstants.decimalsFor(normalizedCurr);
        _amountController.text = draft.amount!.toStringAsFixed(decimals);
      }
      if (draft.description != null && draft.description!.trim().isNotEmpty) {
        _descriptionController.text = draft.description!.trim();
      }
      final draftCategory = draft.category.trim().toUpperCase();
      if (_categories.contains(draftCategory)) {
        _selectedCategory = draftCategory;
      }
      final mappedSplit = draft.splitMethod.apiValue.toUpperCase();
      if (const [
        'EQUAL',
        'EXACT',
        'PERCENTAGE',
        'SHARES',
      ].contains(mappedSplit)) {
        _splitType = mappedSplit;
      }
      if (draft.notes != null && draft.notes!.trim().isNotEmpty) {
        _notesController.text = draft.notes!.trim();
      }
      if (draft.payers.isNotEmpty) {
        final p = draft.payers.first;
        if (!isPlaceholderUserId(p.userId)) {
          _paidByUserId = p.userId;
          _paidByName = p.name;
          _hasExplicitPayerSelection = true;
        }
      }
    }

    _loadContextData();
  }

  void _markDirty() {
    if (!_isDirty) setState(() => _isDirty = true);
  }

  @override
  void dispose() {
    _amountController.dispose();
    _descriptionController.dispose();
    _notesController.dispose();
    _taxController.dispose();
    _tipController.dispose();
    for (final c in _exactControllers.values) {
      c.dispose();
    }
    for (final c in _percentControllers.values) {
      c.dispose();
    }
    for (final c in _sharesControllers.values) {
      c.dispose();
    }
    for (final c in _adjustmentControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<GroupModel> get _activeGroups =>
      _groups.where((g) => !g.isArchived).toList();

  Future<void> _loadContextData() async {
    if (mounted) {
      setState(() {
        _isLoadingContext = true;
        _blockingFetchError = null;
        _contextLoadError = null;
      });
    }

    const requestTimeout = Duration(seconds: 22);
    try {
      final currentUser = await resolveAuthenticatedUser();
      final results = await Future.wait([
        Injection.dataCache.deduplicate(
          'groups:list',
          () => Injection.groupRepository.listGroups().timeout(requestTimeout),
        ),
        Injection.dataCache.deduplicate(
          'friends:list',
          () => Injection.friendRepository
              .listFriends()
              .timeout(requestTimeout)
              .catchError((_) => <FriendModel>[]),
        ),
        Injection.dataCache.deduplicate(
          'profile:entitlements',
          () => Injection.subscriptionRepository
              .getEntitlements()
              .timeout(requestTimeout)
              .then<EntitlementModel?>((v) => v)
              .catchError((_) => null),
        ),
      ]);

      final groups = results[0] as List<GroupModel>;
      final friends = results[1] as List<FriendModel>;
      final entitlement = results[2] as EntitlementModel?;
      Injection.dataCache.setGroups(groups);
      final activeGroups = groups.where((g) => !g.isArchived).toList();

      // Keep account default currency as the initial currency unless editing or manually overridden.
      final accountDefault = await Injection.currencyPreference.load(
        user: currentUser,
      );
      String resolvedCurrency = _selectedCurrency;
      if (widget.initialExpense == null && !_hasManualCurrencySelection) {
        resolvedCurrency =
            (widget.preselectedCurrency != null &&
                widget.preselectedCurrency!.trim().isNotEmpty)
            ? CurrencyConstants.normalize(widget.preselectedCurrency!)
            : accountDefault;
      }

      if (widget.initialExpense == null &&
          _selectedGroupId == null &&
          activeGroups.length == 1) {
        _selectedGroupId = activeGroups.first.id;
      }

      if (mounted) {
        setState(() {
          _currentUser = currentUser;
          _groups = groups;
          _friends = friends;
          if (entitlement != null) {
            _entitlement = entitlement;
          }
          _blockingFetchError = null;
          _contextLoadError = null;
          if (widget.initialExpense == null) {
            _selectedCurrency = resolvedCurrency;
            if (!_hasExplicitPayerSelection &&
                currentUser != null &&
                !isPlaceholderUserId(currentUser.id)) {
              _paidByUserId = currentUser.id;
              _paidByName = currentUser.fullName.isNotEmpty
                  ? currentUser.fullName
                  : 'You';
            }
          }
        });

        if (activeGroups.isNotEmpty || widget.initialExpense != null) {
          await _updateParticipantsForSelection();
        }
        if (mounted) {
          setState(() => _isLoadingContext = false);
        }
      }
    } catch (_) {
      final currentUser = await resolveAuthenticatedUser();
      final cachedGroups = Injection.dataCache.cachedGroups;
      if (mounted) {
        if (cachedGroups != null && cachedGroups.isNotEmpty) {
          setState(() {
            _currentUser = currentUser;
            _groups = cachedGroups;
            if (widget.initialExpense == null && !_hasManualCurrencySelection) {
              _selectedCurrency = Injection.currencyPreference.resolveSync(
                user: currentUser,
                explicitOverride: widget.preselectedCurrency,
              );
            }
            if (currentUser != null && !isPlaceholderUserId(currentUser.id)) {
              if (widget.initialExpense == null &&
                  !_hasExplicitPayerSelection) {
                _paidByUserId = currentUser.id;
                _paidByName = currentUser.fullName.isNotEmpty
                    ? currentUser.fullName
                    : 'You';
              }
            }
            _blockingFetchError = null;
            _isLoadingContext = false;
          });
          await _updateParticipantsForSelection();
        } else {
          setState(() {
            _currentUser = currentUser;
            _isLoadingContext = false;
            _blockingFetchError = 'Unable to load your groups right now. Please check your connection and retry.';
            _contextLoadError = _blockingFetchError;
          });
        }
      }
    }
  }

  Future<void> _updateParticipantsForSelection() async {
    final currentUser = _currentUser ?? await resolveAuthenticatedUser();
    if (!mounted) return;
    _currentUser = currentUser;

    if (_selectedGroupId != null) {
      // Group selected: load group members with canonical UUIDs
      try {
        final detail = await Injection.groupRepository.getGroupDetails(
          _selectedGroupId!,
        );
        final participants = detail.members
            .where((m) => !isPlaceholderUserId(m.userId))
            .map((m) => {'id': m.userId, 'name': m.fullName})
            .toList();
        if (participants.isEmpty &&
            currentUser != null &&
            !isPlaceholderUserId(currentUser.id)) {
          participants.add({
            'id': currentUser.id,
            'name': currentUser.fullName.isNotEmpty
                ? currentUser.fullName
                : 'You',
          });
        }
        if (mounted) {
          setState(() {
            _availableParticipants = participants;
            _selectedParticipantIds = participants.map((p) => p['id']!).toSet();
            if (widget.initialExpense == null && !_hasExplicitPayerSelection) {
              final selfMatch = currentUser != null
                  ? participants
                        .where((p) => p['id'] == currentUser.id)
                        .firstOrNull
                  : null;
              final defaultPayer =
                  selfMatch ??
                  (participants.isNotEmpty ? participants.first : null);
              if (defaultPayer != null) {
                _paidByUserId = defaultPayer['id']!;
                _paidByName = defaultPayer['name']!;
              }
            }
            _contextLoadError = participants.isEmpty
                ? 'No valid group members found. Please reload this group.'
                : null;
            _initParticipantControllers();
            _applyVoiceDraftParticipantOverridesIfNeeded(participants);
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _availableParticipants = [];
            _selectedParticipantIds = {};
            _contextLoadError = 'Unable to load group members. Please check connection and retry.';
          });
        }
      }
    } else {
      // Direct Expense (No Group): authenticated user UUID + friends
      if (currentUser == null || isPlaceholderUserId(currentUser.id)) {
        setState(() {
          _availableParticipants = [];
          _selectedParticipantIds = {};
          _contextLoadError =
              'Authenticated user profile is required to record an expense.';
        });
        return;
      }

      final participants = <Map<String, String>>[
        {
          'id': currentUser.id,
          'name': currentUser.fullName.isNotEmpty
              ? currentUser.fullName
              : 'You',
        },
        ..._friends
            .where((f) => f.id != currentUser.id && !isPlaceholderUserId(f.id))
            .map((f) => {'id': f.id, 'name': f.name}),
      ];
      setState(() {
        _availableParticipants = participants;
        _selectedParticipantIds = participants.map((p) => p['id']!).toSet();
        if (widget.initialExpense == null && !_hasExplicitPayerSelection) {
          _paidByUserId = currentUser.id;
          _paidByName = currentUser.fullName.isNotEmpty
              ? currentUser.fullName
              : 'You';
        }
        _contextLoadError = null;
        _initParticipantControllers();
        _applyVoiceDraftParticipantOverridesIfNeeded(participants);
      });
    }
  }

  void _applyVoiceDraftParticipantOverridesIfNeeded(
    List<Map<String, String>> participants,
  ) {
    if (_appliedVoiceSplits ||
        widget.initialExpense != null ||
        widget.initialVoiceDraft == null) {
      return;
    }
    _appliedVoiceSplits = true;
    final draft = widget.initialVoiceDraft!;
    final validIds = participants.map((p) => p['id']!).toSet();

    final draftParticipantIds = draft.participants
        .map((p) => p.userId)
        .whereType<String>()
        .where(validIds.contains)
        .toSet();
    if (draftParticipantIds.isNotEmpty) {
      _selectedParticipantIds = draftParticipantIds;
    }

    if (draft.payers.isNotEmpty) {
      final payer = draft.payers.first;
      if (validIds.contains(payer.userId)) {
        _paidByUserId = payer.userId;
        _paidByName = payer.name;
        _hasExplicitPayerSelection = true;
      }
    }

    final decimals = CurrencyConstants.decimalsFor(_selectedCurrency);
    for (final s in draft.splits) {
      if (!validIds.contains(s.userId)) continue;
      _exactControllers[s.userId]?.text = s.owedAmount.toStringAsFixed(
        decimals,
      );
      if (s.percentage != null) {
        _percentControllers[s.userId]?.text = s.percentage!.toStringAsFixed(1);
      }
      if (s.shareQuantity != null) {
        _sharesControllers[s.userId]?.text = s.shareQuantity!.toStringAsFixed(
          s.shareQuantity! % 1 == 0 ? 0 : 2,
        );
      }
    }
  }

  void _initParticipantControllers() {
    for (final p in _availableParticipants) {
      final id = p['id']!;
      _exactControllers.putIfAbsent(
        id,
        () => TextEditingController(text: '0.00'),
      );
      _percentControllers.putIfAbsent(
        id,
        () => TextEditingController(
          text: (100 / _availableParticipants.length).toStringAsFixed(1),
        ),
      );
      _sharesControllers.putIfAbsent(
        id,
        () => TextEditingController(text: '1'),
      );
      _adjustmentControllers.putIfAbsent(
        id,
        () => TextEditingController(text: '0.00'),
      );
    }
  }

  Future<bool> _handleWillPop() async {
    final hasContent =
        (_amountController.text.trim().isNotEmpty &&
            _amountController.text.trim() != '0.00' &&
            _amountController.text.trim() != '0') ||
        _descriptionController.text.trim().isNotEmpty;
    if (!_isDirty || !hasContent) return true;

    final discard = await showEvenBillConfirmationSheet(
      context: context,
      icon: Icons.warning_amber_rounded,
      title: 'Discard Unsaved Changes?',
      message: 'You have unsaved changes to this expense. Are you sure you want to discard them?',
      cancelLabel: 'Keep Editing',
      confirmLabel: 'Discard',
      isDestructive: true,
    );

    return discard;
  }

  Future<void> _handleSave() async {
    final isEditing = widget.initialExpense != null;
    if (!isEditing && _activeGroups.isEmpty) {
      AppSnackbar.showError(
        context,
        'Create at least one group before adding expenses.',
      );
      return;
    }

    final amountText = _amountController.text.trim();
    final description = _descriptionController.text.trim();

    if (amountText.isEmpty ||
        double.tryParse(amountText) == null ||
        double.parse(amountText) <= 0) {
      AppSnackbar.showError(
        context,
        'Please enter a valid expense amount greater than 0',
      );
      return;
    }

    if (description.isEmpty) {
      AppSnackbar.showError(
        context,
        'Please enter a description for the expense',
      );
      return;
    }

    if (_selectedParticipantIds.isEmpty) {
      AppSnackbar.showError(
        context,
        _contextLoadError ?? 'Please select at least one participant',
      );
      return;
    }

    if (isPlaceholderUserId(_paidByUserId)) {
      final resolved = _currentUser ?? await resolveAuthenticatedUser();
      if (!mounted) return;
      if (resolved != null && !isPlaceholderUserId(resolved.id)) {
        setState(() {
          _currentUser = resolved;
          _paidByUserId = resolved.id;
          _paidByName = resolved.fullName.isNotEmpty
              ? resolved.fullName
              : 'You';
        });
      } else {
        AppSnackbar.showError(
          context,
          'Authenticated user identity unavailable. Please sign in again.',
        );
        return;
      }
    }

    if (_selectedParticipantIds.any(isPlaceholderUserId)) {
      AppSnackbar.showError(
        context,
        'One or more selected participants lack valid user IDs. Please reload.',
      );
      return;
    }

    final totalAmount = double.parse(amountText);

    if (widget.initialExpense == null &&
        _entitlement != null &&
        !_entitlement!.isPro) {
      final limitInr = _entitlement!.dailyLimitInr ?? 1500.0;
      final remainingInr =
          _entitlement!.dailyRemainingInr ??
          (limitInr - _entitlement!.dailyUsedInr).clamp(0.0, limitInr);
      final estimatedInr = CurrencyConstants.estimateInr(
        totalAmount,
        _selectedCurrency,
      );
      if (remainingInr <= 0.005 || estimatedInr > remainingInr + 0.005) {
        _showLimitReachedDialog(
          context,
          _buildLimitExceededMessage(
            limitInr: limitInr,
            remainingInr: remainingInr,
            requestedInr: estimatedInr,
          ),
        );
        return;
      }
    }

    setState(() => _isSubmitting = true);

    try {
      // Build split payloads based on method
      List<SplitModel>? splits;
      Map<String, double>? percentages;
      Map<String, double>? shares;
      Map<String, double>? adjustments;
      List<ItemizedItemInput>? items;

      if (_splitType == 'EXACT') {
        splits = [];
        double exactSum = 0;
        for (final pId in _selectedParticipantIds) {
          final amt = double.tryParse(_exactControllers[pId]?.text ?? '0') ?? 0;
          exactSum += amt;
          final pName = _availableParticipants.firstWhere(
            (p) => p['id'] == pId,
            orElse: () => {'name': 'User'},
          )['name']!;
          splits.add(SplitModel(userId: pId, fullName: pName, owedAmount: amt));
        }
        if ((exactSum - totalAmount).abs() > 0.05) {
          AppSnackbar.showError(
            context,
            'Exact splits sum (${CurrencyConstants.formatAmount(exactSum, _selectedCurrency)}) must match total (${CurrencyConstants.formatAmount(totalAmount, _selectedCurrency)})',
          );
          setState(() => _isSubmitting = false);
          return;
        }
      } else if (_splitType == 'PERCENTAGE') {
        percentages = {};
        double pctSum = 0;
        for (final pId in _selectedParticipantIds) {
          final pct =
              double.tryParse(_percentControllers[pId]?.text ?? '0') ?? 0;
          pctSum += pct;
          percentages[pId] = pct;
        }
        if ((pctSum - 100.0).abs() > 0.1) {
          AppSnackbar.showError(
            context,
            'Percentages must total exactly 100% (currently $pctSum%)',
          );
          setState(() => _isSubmitting = false);
          return;
        }
      } else if (_splitType == 'SHARES') {
        shares = {};
        for (final pId in _selectedParticipantIds) {
          final sh = double.tryParse(_sharesControllers[pId]?.text ?? '1') ?? 1;
          shares[pId] = sh;
        }
      } else if (_splitType == 'ADJUSTMENT') {
        adjustments = {};
        for (final pId in _selectedParticipantIds) {
          final adj =
              double.tryParse(_adjustmentControllers[pId]?.text ?? '0') ?? 0;
          adjustments[pId] = adj;
        }
      } else if (_splitType == 'ITEMIZED' && _itemizedItems.isNotEmpty) {
        items = _itemizedItems.map((it) {
          return ItemizedItemInput(
            description: it['description'] as String,
            amount: it['amount'] as double,
            participantIds: (it['participant_ids'] as List<dynamic>)
                .map((e) => e.toString())
                .toList(),
          );
        }).toList();
      }

      final payerList = [
        PayerModel(
          userId: _paidByUserId,
          fullName: _paidByName,
          amountPaid: totalAmount,
        ),
      ];

      if (widget.initialExpense != null) {
        await Injection.expenseRepository.updateExpense(
          widget.initialExpense!.id,
          description: description,
          totalAmount: totalAmount,
          currency: _selectedCurrency,
          splitType: _splitType,
          category: _selectedCategory,
          notes: _notesController.text.trim(),
          payers: payerList,
          participantIds: _selectedParticipantIds.toList(),
          splits: splits,
          percentages: percentages,
          shares: shares,
          adjustments: adjustments,
          items: items,
          tax: double.tryParse(_taxController.text) ?? 0,
          tip: double.tryParse(_tipController.text) ?? 0,
        );
        if (mounted) {
          Injection.dataCache.invalidateAfterMutation();
          AppSnackbar.showSuccess(context, 'Expense updated successfully!');
          widget.onSaved();
        }
      } else {
        await Injection.expenseRepository.createExpense(
          groupId: _selectedGroupId,
          description: description,
          totalAmount: totalAmount,
          currency: _selectedCurrency,
          splitType: _splitType,
          category: _selectedCategory,
          notes: _notesController.text.trim(),
          payers: payerList,
          participantIds: _selectedParticipantIds.toList(),
          splits: splits,
          percentages: percentages,
          shares: shares,
          adjustments: adjustments,
          items: items,
          tax: double.tryParse(_taxController.text) ?? 0,
          tip: double.tryParse(_tipController.text) ?? 0,
        );
        if (mounted) {
          Injection.dataCache.invalidateAfterMutation();
          AppSnackbar.showSuccess(
            context,
            'Expense logged and balances recalculated!',
          );
          widget.onSaved();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        final err = e.toString();
        final isLimitLocked =
            (e is ApiException && e.isForbidden) ||
            err.contains('FEATURE_LOCKED') ||
            err.contains('DAILY_EXPENSE_CREATION') ||
            err.contains('daily limit') ||
            err.contains('daily free-plan') ||
            err.contains('403');
        if (isLimitLocked) {
          final parsed = _extractLimitErrorInfo(e);
          _showLimitReachedDialog(context, parsed);
        } else {
          AppSnackbar.showError(context, 'Failed to save expense: $e');
        }
      }
    }
  }

  String _buildLimitExceededMessage({
    required double limitInr,
    required double remainingInr,
    double? requestedInr,
  }) {
    final limitStr = CurrencyConstants.formatInr(limitInr);
    final remStr = CurrencyConstants.formatInr(remainingInr);
    if (remainingInr <= 0.005) {
      return 'You have reached the $limitStr daily free-plan expense limit ($remStr remaining today). '
          'You can wait until your daily limit resets tomorrow (midnight IST), or upgrade to EvenBill Pro for unlimited expenses.';
    }
    if (requestedInr != null && requestedInr > remainingInr) {
      final reqStr = CurrencyConstants.formatInr(requestedInr);
      return 'This expense (~$reqStr) exceeds your remaining $remStr daily free-plan allowance ($limitStr/day). '
          'Reduce the amount to $remStr or less, wait until tomorrow\'s reset, or upgrade to EvenBill Pro.';
    }
    return 'You have reached your daily free-plan allowance of $limitStr ($remStr remaining today). '
        'Wait until tomorrow\'s reset or upgrade to EvenBill Pro for unlimited expenses.';
  }

  String _extractLimitErrorInfo(Object error) {
    double limitInr = _entitlement?.dailyLimitInr ?? 1500.0;
    double? remainingInr = _entitlement?.dailyRemainingInr;
    double? usedInr;
    double? requestedInr;
    String? serverDetail;

    if (error is ApiException && error.details is Map) {
      final rawDetail = (error.details as Map)['detail'];
      final info = rawDetail is Map
          ? rawDetail
          : ((error.details as Map)['code'] == 'FEATURE_LOCKED'
                ? error.details as Map
                : null);
      if (info != null) {
        limitInr = (info['limit'] as num?)?.toDouble() ?? limitInr;
        usedInr = (info['used'] as num?)?.toDouble();
        remainingInr = (info['remaining'] as num?)?.toDouble() ?? remainingInr;
        requestedInr = (info['requested_amount_inr'] as num?)?.toDouble();
        serverDetail = info['detail']?.toString();
        if (_entitlement != null && (usedInr != null || remainingInr != null)) {
          setState(() {
            _entitlement = _entitlement!.copyWith(
              dailyLimitInr: limitInr,
              dailyUsedInr: usedInr ?? _entitlement!.dailyUsedInr,
              dailyRemainingInr:
                  remainingInr ?? _entitlement!.dailyRemainingInr,
            );
          });
        }
      }
    }

    if (serverDetail != null && serverDetail.trim().isNotEmpty) {
      return '${serverDetail.trim()} You can wait until tomorrow\'s daily reset or upgrade to EvenBill Pro.';
    }
    return _buildLimitExceededMessage(
      limitInr: limitInr,
      remainingInr: remainingInr ?? 0.0,
      requestedInr: requestedInr,
    );
  }

  bool _isFreeDailyCapReached() {
    final ent = _entitlement;
    if (ent == null || ent.isPro) return false;
    final limit = ent.dailyLimitInr ?? 1500.0;
    final remaining =
        ent.dailyRemainingInr ?? (limit - ent.dailyUsedInr).clamp(0.0, limit);
    return remaining <= 0.005;
  }

  void _openPaywallFromExpense() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProPaywallScreen(
          onBack: () => Navigator.pop(context),
          onUpgradeSuccess: () async {
            try {
              final ent = await Injection.subscriptionRepository
                  .getEntitlements();
              if (mounted) setState(() => _entitlement = ent);
            } catch (_) {}
          },
        ),
      ),
    );
  }

  Widget _buildFreeDailyLimitBanner(bool isDark) {
    final ent = _entitlement!;
    final limit = ent.dailyLimitInr ?? 1500.0;
    final used = ent.dailyUsedInr;
    final remaining = ent.dailyRemainingInr ?? (limit - used).clamp(0.0, limit);
    final limitStr = CurrencyConstants.formatInr(limit);
    final usedStr = CurrencyConstants.formatInr(used);
    final remStr = CurrencyConstants.formatInr(remaining);
    final ratio = limit > 0 ? (used / limit).clamp(0.0, 1.0) : 0.0;

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _amountController,
      builder: (context, amountValue, _) {
        final entered = double.tryParse(amountValue.text.trim()) ?? 0.0;
        final estInr = entered > 0
            ? CurrencyConstants.estimateInr(entered, _selectedCurrency)
            : 0.0;
        final isAtCap = remaining <= 0.005;
        final willExceed = !isAtCap && estInr > remaining + 0.005;
        final isWarning = isAtCap || willExceed;
        final statusColor = isWarning
            ? AppColors.negative(isDark)
            : AppColors.accent(isDark);

        final summaryText = isAtCap
            ? 'Daily limit reached ($usedStr of $limitStr used today • $remStr remaining). Resets tomorrow.'
            : (willExceed
                  ? '$usedStr of $limitStr used today • $remStr left (~${CurrencyConstants.formatInr(estInr)} exceeds limit)'
                  : '$usedStr of $limitStr used today • $remStr remaining');

        return Container(
          key: const Key('free_daily_limit_banner'),
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: isWarning
                ? AppColors.negative(isDark).withValues(alpha: 0.1)
                : (isDark ? AppColors.darkCard : AppColors.lightCardSubtle),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isWarning
                  ? AppColors.negative(isDark).withValues(alpha: 0.35)
                  : AppColors.borderCol(isDark),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    isWarning
                        ? Icons.warning_amber_rounded
                        : Icons.info_outline_rounded,
                    size: 15,
                    color: statusColor,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      summaryText,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: isWarning
                            ? AppColors.negative(isDark)
                            : AppColors.textSecondaryCol(isDark),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    key: const Key('free_limit_upgrade_cta'),
                    onTap: _openPaywallFromExpense,
                    child: Text(
                      'Upgrade',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.accent(isDark),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 3,
                  backgroundColor: isDark
                      ? AppColors.darkElevated
                      : AppColors.lightBorderSubtle,
                  valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showLimitReachedDialog(BuildContext context, String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    showEvenBillBottomSheet<void>(
      context: context,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EvenBillBottomSheetHeader(
            icon: Icons.lock_clock_rounded,
            title: 'Daily Limit Reached',
            accentColor: accent,
          ),
          const SizedBox(height: 10),
          Text(message, style: const TextStyle(fontSize: 14, height: 1.4)),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.accentSubtle(isDark),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.shield_outlined, size: 18, color: accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Your draft and allocations are preserved. No data will be lost.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Keep Draft'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppColors.onAccent(isDark),
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ProPaywallScreen(
                            onBack: () => Navigator.pop(context),
                            onUpgradeSuccess: () async {
                              try {
                                final ent = await Injection
                                    .subscriptionRepository
                                    .getEntitlements();
                                if (mounted) setState(() => _entitlement = ent);
                              } catch (_) {}
                            },
                          ),
                        ),
                      );
                    },
                    child: const Text('Upgrade to Pro'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<double> _getQuickAmountDeltas() {
    return CurrencyConstants.quickAddDeltasFor(_selectedCurrency);
  }

  void _addQuickAmount(double delta) {
    final cur = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final updated = cur + delta;
    final decimals = CurrencyConstants.decimalsFor(_selectedCurrency);
    setState(() {
      _amountController.text =
          (decimals == 0 || updated.truncateToDouble() == updated)
          ? updated.toInt().toString()
          : updated.toStringAsFixed(decimals);
      _markDirty();
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isEditing = widget.initialExpense != null;
    final activeGroups = _activeGroups;
    final dropdownGroups = isEditing ? _groups : activeGroups;
    final userDefaultCurrency = Injection.currencyPreference.resolveSync(
      user: _currentUser,
    );

    return PopScope(
      canPop: !_isDirty,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        final shouldPop = await _handleWillPop();
        if (shouldPop && context.mounted) {
          widget.onBack();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: () async {
              final shouldPop = await _handleWillPop();
              if (shouldPop) widget.onBack();
            },
          ),
          title: Text(isEditing ? 'Edit Expense' : 'Add Expense'),
          actions: [
            if (isEditing ||
                (!_isLoadingContext &&
                    _blockingFetchError == null &&
                    activeGroups.isNotEmpty))
              TextButton(
                onPressed:
                    (_isSubmitting || (!isEditing && _isFreeDailyCapReached()))
                    ? null
                    : _handleSave,
                child: _isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text(
                        'Save',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
              ),
          ],
        ),
        body: _isLoadingContext
            ? const SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: ShimmerScope(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SyncingProgressStrip(label: 'Preparing expense form...'),
                      SizedBox(height: 16),
                      LoadingSkeleton(
                        width: double.infinity,
                        height: 84,
                        borderRadius: AppRadius.roundedLg,
                      ),
                      SizedBox(height: 16),
                      ExpenseListSkeleton(itemCount: 3),
                    ],
                  ),
                ),
              )
            : (!isEditing &&
                  _blockingFetchError != null &&
                  activeGroups.isEmpty)
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ErrorStateView(
                    title: 'Unable to Load Groups',
                    message: _blockingFetchError!,
                    onRetry: _loadContextData,
                  ),
                ),
              )
            : (!isEditing && activeGroups.isEmpty)
            ? EmptyStateView(
                icon: Icons.group_add_outlined,
                title: 'Create a Group First',
                description: 'You need at least one active group before adding shared expenses. Create your first group to start splitting bills.',
                buttonLabel: 'Create Group',
                onButtonPressed: () {
                  showCreateGroupModal(
                    context: context,
                    onGroupCreated: (newGroup) async {
                      _selectedGroupId = newGroup.id;
                      await _loadContextData();
                    },
                  );
                },
              )
            : SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!isEditing && widget.initialVoiceDraft != null)
                        Container(
                          key: const Key('voice_draft_prefill_banner'),
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accentSubtle(isDark),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: AppColors.accent(isDark)
                                  .withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.graphic_eq_rounded,
                                size: 16,
                                color: AppColors.accent(isDark),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Prefilled from EvenBill Voice draft. Review before saving.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? AppColors.darkTextPrimary
                                        : AppColors.forestGreen,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      // Allowance status banner for Free users (compact inline ribbon)
                      if (!isEditing &&
                          _entitlement != null &&
                          !_entitlement!.isPro)
                        _buildFreeDailyLimitBanner(isDark),

                      // Pro Quick Actions: Scan Receipt, Split Presets, Bank Import (compact horizontal chips)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ActionChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              avatar: Icon(
                                Icons.document_scanner_rounded,
                                size: 14,
                                color: AppColors.accent(isDark),
                              ),
                              label: const Text(
                                'Scan Receipt (OCR)',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11.5,
                                ),
                              ),
                              onPressed: _openReceiptScanner,
                            ),
                            const SizedBox(width: 6),
                            ActionChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              avatar: Icon(
                                Icons.tune_rounded,
                                size: 14,
                                color: AppColors.accent(isDark),
                              ),
                              label: const Text(
                                'Split Presets',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11.5,
                                ),
                              ),
                              onPressed: _openSplitPresets,
                            ),
                            const SizedBox(width: 6),
                            ActionChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              avatar: Icon(
                                Icons.account_balance_rounded,
                                size: 14,
                                color: isDark
                                    ? AppColors.darkAccent
                                    : Colors.indigo,
                              ),
                              label: const Text(
                                'Bank Import',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11.5,
                                ),
                              ),
                              onPressed: _openBankImport,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),

                      // Currency & Amount Input (hero compact)
                      CurrencyAmountField(
                        controller: _amountController,
                        currency: _selectedCurrency,
                        onCurrencyTap: () => _showCurrencyPicker(context),
                      ),

                      // Quick Amount Increment Chips (compact)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 2),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              ..._getQuickAmountDeltas().map((delta) {
                                final sym = AmountDisplay.getCurrencySymbol(
                                  _selectedCurrency,
                                );
                                final label = '+$sym${delta.toInt()}';
                                return Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    label: Text(label),
                                    labelStyle: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: isDark
                                          ? AppColors.darkTextPrimary
                                          : AppColors.accent(false),
                                    ),
                                    backgroundColor: isDark
                                        ? AppColors.darkElevated
                                        : AppColors.accentSubtle(false),
                                    side: BorderSide(
                                      color: isDark
                                          ? AppColors.darkBorder
                                          : AppColors.accent(false)
                                                .withValues(alpha: 0.25),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        isDark ? 8 : 12,
                                      ),
                                    ),
                                    onPressed: () => _addQuickAmount(delta),
                                  ),
                                );
                              }),
                              if (_amountController.text.isNotEmpty &&
                                  _amountController.text != '0' &&
                                  _amountController.text != '0.00')
                                Padding(
                                  padding: const EdgeInsets.only(left: 2),
                                  child: ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    label: const Text('Clear'),
                                    labelStyle: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textMutedCol(isDark),
                                    ),
                                    backgroundColor: Colors.transparent,
                                    side: BorderSide(
                                      color: AppColors.borderCol(isDark),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        isDark ? 8 : 12,
                                      ),
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        _amountController.text = '';
                                        _markDirty();
                                      });
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (_selectedCurrency != userDefaultCurrency)
                        Padding(
                          padding: const EdgeInsets.only(top: 2, bottom: 4),
                          child: Row(
                            children: [
                              Icon(
                                Icons.currency_exchange_rounded,
                                size: 12,
                                color: isDark
                                    ? AppColors.darkAccent
                                    : AppColors.secondaryEvergreen,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  'Original amount preserved ($_selectedCurrency). Converted to $userDefaultCurrency with audited ECB rates.',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: isDark
                                        ? AppColors.darkTextSecondary
                                        : AppColors.secondaryEvergreen,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 6),

                      // Description input
                      AppTextField(
                        label: 'Description',
                        hintText: 'e.g. Dinner, Groceries, Flight tickets',
                        controller: _descriptionController,
                        prefixIcon: Icons.description_outlined,
                      ),
                      const SizedBox(height: 8),

                      // Group & Category in ONE streamlined row
                      Row(
                        children: [
                          // Group Selector
                          Expanded(
                            flex: 5,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Group / Shared Context',
                                  style: AppTypography.labelLarge(isDark)
                                      .copyWith(fontSize: 11.5),
                                ),
                                const SizedBox(height: 3),
                                Container(
                                  height: 40,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? AppColors.darkSurface
                                        : AppColors.lightSurface,
                                    borderRadius: BorderRadius.circular(10),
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
                                          (_selectedGroupId != null &&
                                              dropdownGroups.any(
                                                (g) => g.id == _selectedGroupId,
                                              ))
                                          ? _selectedGroupId
                                          : null,
                                      icon: const Icon(
                                        Icons.arrow_drop_down,
                                        size: 18,
                                      ),
                                      items: [
                                        const DropdownMenuItem<String?>(
                                          value: null,
                                          child: Row(
                                            children: [
                                              Icon(
                                                Icons.person_outline_rounded,
                                                size: 15,
                                              ),
                                              SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  'Direct (No Group)',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                  ),
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        ...dropdownGroups.map(
                                          (g) => DropdownMenuItem<String?>(
                                            value: g.id,
                                            child: Row(
                                              children: [
                                                Icon(
                                                  Icons.group_outlined,
                                                  size: 15,
                                                ),
                                                SizedBox(width: 6),
                                                Expanded(
                                                  child: Text(
                                                    '${g.name} (${g.type})',
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                    ),
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                      onChanged: (val) {
                                        setState(() {
                                          _selectedGroupId = val;
                                          _markDirty();
                                        });
                                        _updateParticipantsForSelection();
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          // Category Selector
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Category',
                                  style: AppTypography.labelLarge(isDark)
                                      .copyWith(fontSize: 11.5),
                                ),
                                const SizedBox(height: 3),
                                Container(
                                  height: 40,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? AppColors.darkSurface
                                        : AppColors.lightSurface,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: isDark
                                          ? AppColors.darkBorder
                                          : AppColors.lightBorder,
                                    ),
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      isExpanded: true,
                                      value: _selectedCategory,
                                      icon: const Icon(
                                        Icons.arrow_drop_down,
                                        size: 18,
                                      ),
                                      items: _categories
                                          .map(
                                            (c) => DropdownMenuItem(
                                              value: c,
                                              child: Row(
                                                children: [
                                                  CategoryIcon(
                                                    category: c,
                                                    size: 16,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Expanded(
                                                    child: Text(
                                                      c,
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          )
                                          .toList(),
                                      onChanged: (val) {
                                        if (val != null) {
                                          setState(() {
                                            _selectedCategory = val;
                                            _markDirty();
                                          });
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      // Paid By & Split Method unified compact card
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? AppColors.darkSurface
                              : AppColors.lightSurface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isDark
                                ? AppColors.darkBorder
                                : AppColors.lightBorder,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        'Paid by: ',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: isDark
                                              ? AppColors.darkTextSecondary
                                              : AppColors.lightTextSecondary,
                                        ),
                                      ),
                                      Flexible(
                                        child: InkWell(
                                          onTap: () =>
                                              _showPaidByPicker(context),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isDark
                                                  ? AppColors.darkElevated
                                                  : AppColors.accentSubtle(
                                                      false,
                                                    ),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: isDark
                                                  ? Border.all(
                                                      color:
                                                          AppColors.darkBorder,
                                                    )
                                                  : null,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    _paidByName,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: AppColors.accent(
                                                        isDark,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 2),
                                                Icon(
                                                  Icons.arrow_drop_down,
                                                  size: 16,
                                                  color: AppColors.accent(
                                                    isDark,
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
                                const SizedBox(width: 8),
                                Text(
                                  'Split method',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? AppColors.darkTextMuted
                                        : AppColors.lightTextMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  ActionPill(
                                    label: 'Equally (=)',
                                    isSelected: _splitType == 'EQUAL',
                                    onTap: () {
                                      setState(() => _splitType = 'EQUAL');
                                      _markDirty();
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  ActionPill(
                                    label:
                                        'Exact Amounts (${AmountDisplay.getCurrencySymbol(_selectedCurrency)})',
                                    isSelected: _splitType == 'EXACT',
                                    onTap: () {
                                      setState(() => _splitType = 'EXACT');
                                      _markDirty();
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  ActionPill(
                                    label: 'Percentages (%)',
                                    isSelected: _splitType == 'PERCENTAGE',
                                    onTap: () {
                                      setState(() => _splitType = 'PERCENTAGE');
                                      _markDirty();
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  ActionPill(
                                    label: 'Shares (1x, 2x)',
                                    isSelected: _splitType == 'SHARES',
                                    onTap: () {
                                      setState(() => _splitType = 'SHARES');
                                      _markDirty();
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  ActionPill(
                                    label: 'Adjustments (+/-)',
                                    isSelected: _splitType == 'ADJUSTMENT',
                                    onTap: () {
                                      setState(() => _splitType = 'ADJUSTMENT');
                                      _markDirty();
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  ActionPill(
                                    label: 'Itemized (Receipt)',
                                    isSelected: _splitType == 'ITEMIZED',
                                    onTap: () {
                                      setState(() => _splitType = 'ITEMIZED');
                                      _markDirty();
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),

                      // Participants Selector & Split Breakdown Card (Compact)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? AppColors.darkSurface
                              : AppColors.lightSurface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isDark
                                ? AppColors.darkBorder
                                : AppColors.lightBorder,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Split Between (${_selectedParticipantIds.length}/${_availableParticipants.length})',
                                  style: AppTypography.labelLarge(isDark)
                                      .copyWith(fontSize: 12),
                                ),
                                if (_availableParticipants.length > 1)
                                  InkWell(
                                    onTap: () {
                                      setState(() {
                                        if (_selectedParticipantIds.length ==
                                            _availableParticipants.length) {
                                          final fallbackId =
                                              (_paidByUserId.isNotEmpty &&
                                                  !isPlaceholderUserId(
                                                    _paidByUserId,
                                                  ))
                                              ? _paidByUserId
                                              : _availableParticipants
                                                    .map((p) => p['id'] ?? '')
                                                    .firstWhere(
                                                      (id) =>
                                                          id.isNotEmpty &&
                                                          !isPlaceholderUserId(
                                                            id,
                                                          ),
                                                      orElse: () => '',
                                                    );
                                          _selectedParticipantIds =
                                              fallbackId.isNotEmpty
                                              ? {fallbackId}
                                              : {};
                                        } else {
                                          _selectedParticipantIds =
                                              _availableParticipants
                                                  .map((p) => p['id']!)
                                                  .toSet();
                                        }
                                        _markDirty();
                                      });
                                    },
                                    child: Text(
                                      _selectedParticipantIds.length ==
                                              _availableParticipants.length
                                          ? 'Reset'
                                          : 'Select All',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.accent(isDark),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            if (_availableParticipants.length <= 1 &&
                                _contextLoadError == null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  'Solo expense: only you are included, so balances with others stay at 0 until another member is added.',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isDark
                                        ? AppColors.darkTextMuted
                                        : AppColors.lightTextMuted,
                                  ),
                                ),
                              ),
                            ..._availableParticipants.map((p) {
                              final id = p['id']!;
                              final name = p['name']!;
                              final isIncluded = _selectedParticipantIds
                                  .contains(id);
                              final totalAmt =
                                  double.tryParse(
                                    _amountController.text.trim(),
                                  ) ??
                                  0.0;
                              final activeCount =
                                  _selectedParticipantIds.isEmpty
                                  ? 1
                                  : _selectedParticipantIds.length;
                              final equalShare = isIncluded
                                  ? totalAmt / activeCount
                                  : 0.0;
                              final sym = AmountDisplay.getCurrencySymbol(
                                _selectedCurrency,
                              );

                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2.0,
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 26,
                                      height: 26,
                                      child: Checkbox(
                                        value: isIncluded,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        visualDensity: VisualDensity.compact,
                                        onChanged: (val) {
                                          setState(() {
                                            if (val == true) {
                                              _selectedParticipantIds.add(id);
                                            } else {
                                              if (_selectedParticipantIds
                                                      .length >
                                                  1) {
                                                _selectedParticipantIds.remove(
                                                  id,
                                                );
                                              }
                                            }
                                            _markDirty();
                                          });
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        name,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: isIncluded
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: isIncluded
                                              ? (isDark
                                                    ? AppColors.darkTextPrimary
                                                    : AppColors.primaryText)
                                              : (isDark
                                                    ? AppColors.darkTextMuted
                                                    : AppColors.lightTextMuted),
                                        ),
                                      ),
                                    ),
                                    if (_splitType == 'EQUAL' &&
                                        isIncluded &&
                                        totalAmt > 0)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.accentSubtle(isDark),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: Text(
                                          '$sym${equalShare.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.accent(isDark),
                                          ),
                                        ),
                                      ),
                                    if (isIncluded && _splitType == 'EXACT')
                                      SizedBox(
                                        width: 80,
                                        height: 34,
                                        child: TextField(
                                          controller: _exactControllers[id],
                                          keyboardType:
                                              const TextInputType.numberWithOptions(
                                                decimal: true,
                                              ),
                                          decoration: InputDecoration(
                                            isDense: true,
                                            prefixText: sym,
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 4,
                                                ),
                                          ),
                                        ),
                                      )
                                    else if (isIncluded &&
                                        _splitType == 'PERCENTAGE')
                                      SizedBox(
                                        width: 70,
                                        height: 34,
                                        child: TextField(
                                          controller: _percentControllers[id],
                                          keyboardType:
                                              const TextInputType.numberWithOptions(
                                                decimal: true,
                                              ),
                                          decoration: const InputDecoration(
                                            isDense: true,
                                            suffixText: '%',
                                            contentPadding:
                                                EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 4,
                                                ),
                                          ),
                                        ),
                                      )
                                    else if (isIncluded &&
                                        _splitType == 'SHARES')
                                      SizedBox(
                                        width: 60,
                                        height: 34,
                                        child: TextField(
                                          controller: _sharesControllers[id],
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            isDense: true,
                                            suffixText: 'x',
                                            contentPadding:
                                                EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 4,
                                                ),
                                          ),
                                        ),
                                      )
                                    else if (isIncluded &&
                                        _splitType == 'ADJUSTMENT')
                                      SizedBox(
                                        width: 80,
                                        height: 34,
                                        child: TextField(
                                          controller:
                                              _adjustmentControllers[id],
                                          keyboardType:
                                              const TextInputType.numberWithOptions(
                                                decimal: true,
                                                signed: true,
                                              ),
                                          decoration: const InputDecoration(
                                            isDense: true,
                                            prefixText: '+/-',
                                            contentPadding:
                                                EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 4,
                                                ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),

                      // Itemized Breakdown (if ITEMIZED split selected)
                      if (_splitType == 'ITEMIZED') ...[
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Line Items',
                                      style: AppTypography.labelLarge(isDark),
                                    ),
                                    TextButton.icon(
                                      icon: const Icon(Icons.add, size: 16),
                                      label: const Text('Add Item'),
                                      onPressed: () =>
                                          _showAddItemDialog(context),
                                    ),
                                  ],
                                ),
                                if (_itemizedItems.isEmpty)
                                  const Text(
                                    'No line items yet. Tap Add Item to specify items.',
                                    style: TextStyle(
                                      color: Colors.grey,
                                      fontSize: 12,
                                    ),
                                  )
                                else
                                  ..._itemizedItems.map(
                                    (it) => ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      title: Text(
                                        it['description'] as String,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Assigned to ${(it['participant_ids'] as List).length} members',
                                      ),
                                      trailing: Text(
                                        CurrencyConstants.formatAmount(
                                          it['amount'] as double,
                                          _selectedCurrency,
                                        ),
                                      ),
                                    ),
                                  ),
                                const Divider(),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _taxController,
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        decoration: const InputDecoration(
                                          labelText: 'Tax Amount',
                                          isDense: true,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: TextField(
                                        controller: _tipController,
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        decoration: const InputDecoration(
                                          labelText: 'Tip Amount',
                                          isDense: true,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],

                      PrimaryButton(
                        key: const Key('save_expense_primary_button'),
                        label: _isSubmitting
                            ? 'Saving...'
                            : (!isEditing && _isFreeDailyCapReached())
                            ? 'Daily Limit Reached'
                            : (isEditing ? 'Update Expense' : 'Save Expense'),
                        onPressed: (!isEditing && _isFreeDailyCapReached())
                            ? null
                            : (_isSubmitting ? () {} : _handleSave),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  void _showAddItemDialog(BuildContext context) {
    final itemDesc = TextEditingController();
    final itemAmt = TextEditingController();
    final assigned = Set<String>.from(_selectedParticipantIds);

    showEvenBillBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDS) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const EvenBillBottomSheetHeader(
              icon: Icons.receipt_long_rounded,
              title: 'Add Line Item',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: itemDesc,
              decoration: const InputDecoration(labelText: 'Item Name'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: itemAmt,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Price'),
            ),
            const SizedBox(height: 12),
            const Text(
              'Assigned To:',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
            ),
            ..._availableParticipants.map((p) {
              final isChecked = assigned.contains(p['id']);
              return CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(p['name']!),
                value: isChecked,
                onChanged: (val) {
                  setDS(() {
                    if (val == true) {
                      assigned.add(p['id']!);
                    } else {
                      assigned.remove(p['id']!);
                    }
                  });
                },
              );
            }),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel'),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton(
                      onPressed: () {
                        final amt = double.tryParse(itemAmt.text) ?? 0;
                        if (itemDesc.text.isNotEmpty &&
                            amt > 0 &&
                            assigned.isNotEmpty) {
                          setState(() {
                            _itemizedItems.add({
                              'description': itemDesc.text.trim(),
                              'amount': amt,
                              'participant_ids': assigned.toList(),
                            });
                            _markDirty();
                          });
                          Navigator.pop(ctx);
                        }
                      },
                      child: const Text('Add'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showCurrencyPicker(BuildContext context) {
    showCurrencyPickerSheet(
      context: context,
      selectedCurrency: _selectedCurrency,
      title: 'Select Expense Currency',
      badgeText: 'For this expense',
      onSelected: (selected) {
        setState(() {
          _selectedCurrency = selected.code;
          _hasManualCurrencySelection = true;
        });
        _markDirty();
      },
    );
  }

  void _showPaidByPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.roundedTopSheet,
      ),
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 20),
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Text(
              'Who Paid For This Bill?',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            ),
          ),
          ..._availableParticipants.map(
            (p) => ListTile(
              title: Text(
                p['name']!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              trailing: _paidByUserId == p['id']
                  ? Icon(
                      Icons.check,
                      color: AppColors.accent(
                        Theme.of(ctx).brightness == Brightness.dark,
                      ),
                    )
                  : null,
              onTap: () {
                setState(() {
                  _paidByUserId = p['id']!;
                  _paidByName = p['name']!;
                  _hasExplicitPayerSelection = true;
                });
                _markDirty();
                Navigator.pop(ctx);
              },
            ),
          ),
        ],
      ),
    );
  }

  void _openReceiptScanner() {
    final isPro = _entitlement?.isPro ?? false;
    if (!isPro) {
      _showProGateDialog(
        title: 'Receipt Scanning & OCR',
        description: 'Auto-extract line items, taxes, tips, and assign individual diners to items with EvenBill Pro.',
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ReceiptReviewModal(
        participants: _availableParticipants,
        onConfirmed: (confirmed) {
          setState(() {
            _descriptionController.text = confirmed.merchant;
            _amountController.text = confirmed.totalAmount.toStringAsFixed(2);
            _selectedCurrency = confirmed.currency;
            if (confirmed.items.isNotEmpty) {
              _splitType = 'ITEMIZED';
              _itemizedItems.clear();
              for (final it in confirmed.items) {
                _itemizedItems.add({
                  'description': it.description,
                  'amount': it.amount,
                  'participant_ids': it.assignedParticipantIds.isNotEmpty
                      ? it.assignedParticipantIds
                      : _selectedParticipantIds.toList(),
                });
              }
              _taxController.text = confirmed.tax.toStringAsFixed(2);
              _tipController.text = confirmed.tip.toStringAsFixed(2);
            }
            _markDirty();
          });
          AppSnackbar.showSuccess(
            context,
            'Receipt items confirmed and applied to expense!',
          );
        },
      ),
    );
  }

  void _openSplitPresets() {
    if (_selectedGroupId == null) {
      AppSnackbar.showError(
        context,
        'Please select a group first to apply saved group split presets.',
      );
      return;
    }

    final isPro = _entitlement?.isPro ?? false;
    if (!isPro) {
      _showProGateDialog(
        title: 'Saved Group Split Presets',
        description: 'Save custom recurring split ratios (e.g. 60/40 or custom weighted shares) for your group with EvenBill Pro.',
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SplitPresetPickerModal(
        groupId: _selectedGroupId!,
        members: _availableParticipants,
        onTemplateSelected: (tmpl) {
          setState(() {
            _splitType = tmpl.splitType;
            if (tmpl.splitType == 'PERCENTAGE') {
              for (final alloc in tmpl.allocations) {
                _percentControllers[alloc.userId]?.text = alloc.value
                    .toStringAsFixed(0);
              }
            } else if (tmpl.splitType == 'SHARES') {
              for (final alloc in tmpl.allocations) {
                _sharesControllers[alloc.userId]?.text = alloc.value
                    .toStringAsFixed(0);
              }
            } else if (tmpl.splitType == 'EXACT') {
              for (final alloc in tmpl.allocations) {
                _exactControllers[alloc.userId]?.text = alloc.value
                    .toStringAsFixed(2);
              }
            }
            _markDirty();
          });
          AppSnackbar.showSuccess(
            context,
            'Applied split preset "${tmpl.name}"',
          );
        },
      ),
    );
  }

  void _openBankImport() {
    final isPro = _entitlement?.isPro ?? false;
    if (!isPro) {
      _showProGateDialog(
        title: 'Open Banking Import',
        description: 'Securely sync and import read-only transactions from your bank with EvenBill Pro.',
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => BankImportSheet(
        onBack: () => Navigator.of(ctx).pop(),
        onTransactionSelected: (tx) {
          setState(() {
            _descriptionController.text = tx.suggestedExpenseDescription;
            _amountController.text = tx.amount.toStringAsFixed(2);
            _selectedCurrency = tx.currency;
            _selectedCategory = tx.category.toUpperCase();
            _markDirty();
          });
          AppSnackbar.showSuccess(
            context,
            'Imported bank transaction: ${tx.merchantName}',
          );
        },
      ),
    );
  }

  void _showProGateDialog({
    required String title,
    required String description,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    showEvenBillBottomSheet<void>(
      context: context,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EvenBillBottomSheetHeader(
            icon: Icons.star_rounded,
            title: title,
            subtitle: description,
            accentColor: accent,
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancel'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppColors.onAccent(isDark),
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ProPaywallScreen(
                            onBack: () => Navigator.pop(context),
                            onUpgradeSuccess: () async {
                              try {
                                final ent = await Injection
                                    .subscriptionRepository
                                    .getEntitlements();
                                if (mounted) setState(() => _entitlement = ent);
                              } catch (_) {}
                            },
                          ),
                        ),
                      );
                    },
                    child: const Text('Unlock with Pro'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
