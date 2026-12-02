import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/di/injection.dart';
import '../../core/models/expense_model.dart';
import '../../core/models/group_model.dart';
import '../../core/models/user_model.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/identity_utils.dart';
import '../../core/utils/upi_qr_parser.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/inputs/app_text_field.dart';

enum _ConfirmationStage {
  review,
  awaitingExternalConfirmation,
  paymentConfirmedReadyToRecord,
}

typedef ExternalUpiLauncher = Future<bool> Function(Uri upiUri);

class UpiPaymentConfirmationScreen extends StatefulWidget {
  final UpiPaymentPayload payload;
  final String defaultCurrency;
  final Function(ExpenseModel)? onPaymentRecorded;
  final ExternalUpiLauncher? upiLauncher;

  const UpiPaymentConfirmationScreen({
    super.key,
    required this.payload,
    this.defaultCurrency = 'INR',
    this.onPaymentRecorded,
    this.upiLauncher,
  });

  @override
  State<UpiPaymentConfirmationScreen> createState() =>
      _UpiPaymentConfirmationScreenState();
}

class _UpiPaymentConfirmationScreenState
    extends State<UpiPaymentConfirmationScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  late final TextEditingController _noteController;

  _ConfirmationStage _stage = _ConfirmationStage.review;
  bool _didLaunchUpiApp = false;
  bool _isLaunchingUpi = false;
  bool _isLoadingGroups = true;
  bool _isRecordingExpense = false;
  double? _confirmedAmount;

  UserModel? _currentUser;
  List<GroupModel> _groups = [];
  GroupModel? _selectedGroup;
  List<GroupMemberModel> _groupMembers = [];
  Set<String> _selectedMemberIds = {};
  bool _splitWithGroup = false;
  String _selectedCategory = 'GENERAL';
  String? _groupLoadError;

  static const List<({String code, String label})> _categories = [
    (code: 'FOOD', label: 'Food & Dining'),
    (code: 'GROCERIES', label: 'Groceries'),
    (code: 'TRAVEL', label: 'Travel'),
    (code: 'UTILITIES', label: 'Utilities'),
    (code: 'ENTERTAINMENT', label: 'Entertainment'),
    (code: 'GENERAL', label: 'General'),
  ];

  @override
  void initState() {
    super.initState();
    final initialAmount = widget.payload.amount;
    _amountController = TextEditingController(
      text: initialAmount != null ? initialAmount.toStringAsFixed(2) : '',
    );
    _noteController = TextEditingController(
      text: widget.payload.transactionNote ?? '',
    );
    _loadContextData();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _loadContextData() async {
    try {
      final results = await Future.wait([
        Injection.authRepository.getMe(),
        Injection.groupRepository.listGroups(),
      ]);
      if (!mounted) return;
      final user = results[0] as UserModel;
      final groups = results[1] as List<GroupModel>;
      setState(() {
        _currentUser = user;
        _groups = groups;
        _isLoadingGroups = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoadingGroups = false;
        _groupLoadError = 'Unable to load groups right now.';
      });
    }
  }

  Future<void> _onGroupSelected(GroupModel? group) async {
    setState(() {
      _selectedGroup = group;
      _splitWithGroup = group != null;
      _groupMembers = [];
      _selectedMemberIds = {};
    });
    if (group == null) return;
    try {
      final details = await Injection.groupRepository.getGroupDetails(group.id);
      if (!mounted || _selectedGroup?.id != group.id) return;
      final activeIds = details.members
          .where((m) => !isPlaceholderUserId(m.userId))
          .map((m) => m.userId)
          .toSet();
      setState(() {
        _groupMembers = details.members;
        _selectedMemberIds = activeIds;
      });
    } catch (_) {
      if (!mounted) return;
      AppSnackbar.showError(
        context,
        'Failed to load members for ${group.name}',
      );
    }
  }

  String? _validateAmount(String? rawValue) {
    if (widget.payload.hasFixedAmount) {
      return null;
    }
    final clean = (rawValue ?? '').trim();
    if (clean.isEmpty) {
      return 'Please enter the amount to pay';
    }
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(clean)) {
      return 'Enter a valid amount (up to 2 decimal places)';
    }
    final parsed = double.tryParse(clean);
    if (parsed == null || parsed.isNaN || parsed <= 0) {
      return 'Amount must be greater than zero';
    }
    final minAmount = widget.payload.minimumAmount;
    if (minAmount != null && parsed + 1e-9 < minAmount) {
      return 'Minimum amount for this QR is ₹${minAmount.toStringAsFixed(2)}';
    }
    return null;
  }

  double get _effectiveAmount {
    if (widget.payload.hasFixedAmount) {
      return widget.payload.amount!;
    }
    return double.tryParse(_amountController.text.trim()) ?? 0.0;
  }

  Future<bool> _launchUpiApp(Uri uri) async {
    if (widget.upiLauncher != null) {
      return await widget.upiLauncher!(uri);
    }
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  Future<void> _handlePrepareAndOpenUpi() async {
    if (_isLaunchingUpi) return;
    final formValid = _formKey.currentState?.validate() ?? false;
    if (!formValid) return;

    final amount = _effectiveAmount;
    if (amount <= 0) return;

    FocusScope.of(context).unfocus();
    setState(() {
      _isLaunchingUpi = true;
      _confirmedAmount = amount;
    });

    final uri = widget.payload.buildPaymentUri(
      confirmedAmount: amount,
      customNote: _noteController.text,
    );

    final launched = await _launchUpiApp(uri);
    if (!mounted) return;
    setState(() {
      _isLaunchingUpi = false;
      _didLaunchUpiApp = launched;
      _stage = _ConfirmationStage.awaitingExternalConfirmation;
    });
  }

  Future<void> _handleConfirmCompleted() async {
    setState(() {
      _stage = _ConfirmationStage.paymentConfirmedReadyToRecord;
    });
  }

  void _handlePaymentCancelled() {
    setState(() {
      _stage = _ConfirmationStage.review;
    });
    AppSnackbar.showInfo(
      context,
      'Payment not confirmed. No expense was recorded.',
    );
  }

  Future<void> _handleRecordExpense() async {
    if (_isRecordingExpense) return;
    final amount = _confirmedAmount ?? _effectiveAmount;
    if (amount <= 0) return;

    UserModel? user = _currentUser;
    if (user == null) {
      try {
        user = await Injection.authRepository.getMe();
      } catch (e) {
        if (!mounted) return;
        AppSnackbar.showError(
          context,
          e is ApiException
              ? e.message
              : 'Unable to verify your EvenBill session.',
        );
        return;
      }
    }

    if (!mounted) return;

    final participantIds = <String>{
      user.id,
      if (_splitWithGroup && _selectedGroup != null) ..._selectedMemberIds,
    }.where((id) => !isPlaceholderUserId(id)).toList();

    final noteText = _noteController.text.trim();
    final description = noteText.isNotEmpty
        ? noteText
        : '${widget.payload.payeeName} (${widget.payload.payeeVpa})';
    final trSuffix = widget.payload.transactionRef != null
        ? ' • Ref: ${widget.payload.transactionRef}'
        : '';

    setState(() => _isRecordingExpense = true);
    try {
      final recorded = await Injection.expenseRepository.createExpense(
        groupId: _splitWithGroup ? _selectedGroup?.id : null,
        description: description,
        totalAmount: amount,
        currency: widget.payload.currency,
        category: _selectedCategory,
        splitType: 'EQUAL',
        payers: [
          PayerModel(
            userId: user.id,
            fullName: user.fullName,
            amountPaid: amount,
          ),
        ],
        participantIds: participantIds,
        notes:
            'Paid ${CurrencyConstants.symbolFor(widget.payload.currency)}${amount.toStringAsFixed(2)} via external UPI app to ${widget.payload.payeeVpa}$trSuffix',
      );
      if (!mounted) return;
      setState(() => _isRecordingExpense = false);
      AppSnackbar.showSuccess(context, 'Expense recorded in EvenBill');
      widget.onPaymentRecorded?.call(recorded);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isRecordingExpense = false);
      AppSnackbar.showError(
        context,
        e is ApiException ? e.message : 'Unable to record expense: $e',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final symbol = CurrencyConstants.symbolFor(widget.payload.currency);
    final currentAmount = _confirmedAmount ?? _effectiveAmount;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back to Scanner',
          onPressed: () => Navigator.of(context).pop(false),
        ),
        title: const Text('Confirm UPI Payment'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildPayeeDetailsCard(isDark, accent),
                const SizedBox(height: AppSpacing.md),
                _buildAmountCard(isDark, accent, symbol, currentAmount),
                const SizedBox(height: AppSpacing.md),
                if (_stage == _ConfirmationStage.review)
                  _buildReviewActions(isDark, accent),
                if (_stage == _ConfirmationStage.awaitingExternalConfirmation)
                  _buildAwaitingConfirmationCard(
                    isDark,
                    accent,
                    symbol,
                    currentAmount,
                  ),
                if (_stage == _ConfirmationStage.paymentConfirmedReadyToRecord)
                  _buildRecordExpenseCard(
                    isDark,
                    accent,
                    symbol,
                    currentAmount,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPayeeDetailsCard(bool isDark, Color accent) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: accent.withValues(alpha: 0.14),
                  child: Icon(Icons.storefront_rounded, color: accent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Payee Details',
                        style: AppTypography.bodySmall(isDark)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.payload.payeeName,
                        style: AppTypography.titleLarge(isDark)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    widget.payload.currency,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),
            _DetailRow(
              label: 'UPI ID',
              value: widget.payload.payeeVpa,
              isDark: isDark,
            ),
            if (widget.payload.transactionRef != null) ...[
              const SizedBox(height: 6),
              _DetailRow(
                label: 'Reference',
                value: widget.payload.transactionRef!,
                isDark: isDark,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAmountCard(
    bool isDark,
    Color accent,
    String symbol,
    double currentAmount,
  ) {
    final isLockedByQr = widget.payload.hasFixedAmount;
    final canEdit = _stage == _ConfirmationStage.review && !isLockedByQr;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Amount to Pay',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color:
                        (isLockedByQr ? accent : AppColors.textMutedCol(isDark))
                            .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    isLockedByQr ? 'Set by QR' : 'Enter Amount',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: isLockedByQr
                          ? accent
                          : AppColors.textSecondaryCol(isDark),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            TextFormField(
              key: const Key('upi_amount_input'),
              controller: _amountController,
              readOnly: !canEdit,
              autofocus: canEdit,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
              ],
              onChanged: (_) => setState(() {}),
              validator: _validateAmount,
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimaryCol(isDark),
              ),
              decoration: InputDecoration(
                prefixText: '$symbol ',
                prefixStyle: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
                hintText: '0.00',
                helperText: isLockedByQr
                    ? 'This QR includes a fixed payment amount.'
                    : (widget.payload.minimumAmount != null
                          ? 'Minimum amount: $symbol${widget.payload.minimumAmount!.toStringAsFixed(2)}'
                          : null),
                filled: true,
                fillColor: isDark
                    ? AppColors.darkElevated
                    : AppColors.lightCardSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: AppColors.borderCol(isDark)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: AppColors.borderCol(isDark)),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              label: 'Note (Optional)',
              hintText: 'Add a note for this payment or split',
              controller: _noteController,
              enabled: _stage == _ConfirmationStage.review,
              prefixIcon: Icons.edit_note_rounded,
            ),
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Amount that will be used',
                      style: AppTypography.bodySmall(isDark)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    currentAmount > 0
                        ? '$symbol${currentAmount.toStringAsFixed(2)} ${widget.payload.currency}'
                        : '—',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReviewActions(bool isDark, Color accent) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'EvenBill hands off your payment to an external UPI app on this device. You will confirm whether the payment succeeded before logging an expense.',
          style: AppTypography.bodySmall(isDark),
        ),
        const SizedBox(height: AppSpacing.md),
        PrimaryButton(
          key: const Key('continue_to_upi_button'),
          label: 'Continue & Open UPI App',
          icon: Icons.open_in_new_rounded,
          isLoading: _isLaunchingUpi,
          onPressed: _handlePrepareAndOpenUpi,
        ),
      ],
    );
  }

  Widget _buildAwaitingConfirmationCard(
    bool isDark,
    Color accent,
    String symbol,
    double amount,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  _didLaunchUpiApp
                      ? Icons.hourglass_top_rounded
                      : Icons.info_outline_rounded,
                  color: _didLaunchUpiApp
                      ? accent
                      : AppColors.warningCol(isDark),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _didLaunchUpiApp
                        ? 'Waiting for UPI Confirmation'
                        : 'Could Not Open a UPI App',
                    style: AppTypography.titleMedium(isDark)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _didLaunchUpiApp
                  ? 'Did your payment of $symbol${amount.toStringAsFixed(2)} to ${widget.payload.payeeName} succeed? EvenBill does not mark a payment as completed automatically.'
                  : 'No external UPI app opened on this device. Only confirm completion if you actually paid $symbol${amount.toStringAsFixed(2)} in another UPI app.',
              style: AppTypography.bodySmall(isDark),
            ),
            const SizedBox(height: AppSpacing.md),
            PrimaryButton(
              key: const Key('confirm_payment_completed_button'),
              label: 'Yes, I Completed the Payment',
              icon: Icons.check_circle_outline_rounded,
              onPressed: _handleConfirmCompleted,
            ),
            const SizedBox(height: AppSpacing.xs),
            OutlinedButton(
              key: const Key('cancel_payment_confirmation_button'),
              onPressed: _handlePaymentCancelled,
              child: const Text('No, Payment Failed or Cancelled'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecordExpenseCard(
    bool isDark,
    Color accent,
    String symbol,
    double amount,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.positive(isDark).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.verified_rounded,
                    color: AppColors.positive(isDark),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Payment confirmed ($symbol${amount.toStringAsFixed(2)}). Record this in EvenBill to keep balances synced.',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimaryCol(isDark),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'Category',
              style: AppTypography.labelLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _categories.map((cat) {
                final selected = _selectedCategory == cat.code;
                return ChoiceChip(
                  label: Text(cat.label),
                  selected: selected,
                  onSelected: (_) =>
                      setState(() => _selectedCategory = cat.code),
                );
              }).toList(),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'Split with Group (Optional)',
              style: AppTypography.labelLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            if (_isLoadingGroups)
              const LinearProgressIndicator(minHeight: 2)
            else if (_groupLoadError != null)
              Text(_groupLoadError!, style: AppTypography.bodySmall(isDark))
            else if (_groups.isEmpty)
              Text(
                'No groups yet — this will be saved as a personal expense.',
                style: AppTypography.bodySmall(isDark),
              )
            else ...[
              DropdownButtonFormField<GroupModel?>(
                initialValue: _selectedGroup,
                isExpanded: true,
                decoration: InputDecoration(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                items: [
                  const DropdownMenuItem<GroupModel?>(
                    value: null,
                    child: Text(
                      'Personal Expense (No Split)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ..._groups.map(
                    (g) => DropdownMenuItem<GroupModel?>(
                      value: g,
                      child: Text(g.name, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
                onChanged: _onGroupSelected,
              ),
              if (_splitWithGroup && _groupMembers.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  'Split equally with (${_selectedMemberIds.length} members):',
                  style: AppTypography.bodySmall(isDark),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _groupMembers.map((m) {
                    final isMe = m.userId == _currentUser?.id;
                    final checked = _selectedMemberIds.contains(m.userId);
                    return FilterChip(
                      label: Text(isMe ? '${m.fullName} (You)' : m.fullName),
                      selected: checked,
                      onSelected: (val) {
                        setState(() {
                          if (val) {
                            _selectedMemberIds.add(m.userId);
                          } else if (_selectedMemberIds.length > 1) {
                            _selectedMemberIds.remove(m.userId);
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
              ],
            ],
            const SizedBox(height: AppSpacing.md),
            PrimaryButton(
              key: const Key('record_upi_expense_button'),
              label: _splitWithGroup && _selectedGroup != null
                  ? 'Record & Split in ${_selectedGroup!.name}'
                  : 'Record Expense in EvenBill',
              icon: Icons.receipt_long_rounded,
              isLoading: _isRecordingExpense,
              onPressed: _handleRecordExpense,
            ),
            const SizedBox(height: AppSpacing.xs),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Done Without Recording Expense'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isDark;

  const _DetailRow({
    required this.label,
    required this.value,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(label, style: AppTypography.bodySmall(isDark)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimaryCol(isDark),
            ),
          ),
        ),
      ],
    );
  }
}
