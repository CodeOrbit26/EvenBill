import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/group_model.dart';
import '../../core/models/splitwise_import_model.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/financial/amount_display.dart';

/// Guided Splitwise CSV historical group import workflow:
/// 1) Select CSV file (or paste CSV content) and target group
/// 2) Inspect member identity mappings, diagnostics & before/after balances
/// 3) Execute idempotent, ledger-reconciled import
class SplitwiseImportScreen extends StatefulWidget {
  final GroupModel? initialGroup;
  final String? initialCsvContent;
  final String? initialFileName;
  final Future<SplitwiseImportPreviewModel> Function(
    SplitwiseImportRequestPayload payload,
  )?
  onPreviewOverride;
  final Future<SplitwiseImportExecuteModel> Function(
    SplitwiseImportRequestPayload payload,
  )?
  onExecuteOverride;

  const SplitwiseImportScreen({
    super.key,
    this.initialGroup,
    this.initialCsvContent,
    this.initialFileName,
    this.onPreviewOverride,
    this.onExecuteOverride,
  });

  @override
  State<SplitwiseImportScreen> createState() => _SplitwiseImportScreenState();
}

class _SplitwiseImportScreenState extends State<SplitwiseImportScreen> {
  final TextEditingController _groupNameController = TextEditingController();
  final TextEditingController _csvPasteController = TextEditingController();

  String? _selectedGroupId;
  String? _pickedFileName;
  String? _csvContent;
  bool _showPasteInput = false;
  bool _createGroupIfMissing = false;
  final bool _simplifyDebts = true;
  final bool _skipDuplicateRows = true;

  final Map<String, String> _manualMemberMappings = {};

  bool _isPreviewing = false;
  bool _isExecuting = false;
  String? _errorMessage;
  SplitwiseImportPreviewModel? _preview;
  SplitwiseImportExecuteModel? _executeResult;

  @override
  void initState() {
    super.initState();
    _selectedGroupId = widget.initialGroup?.id;
    _groupNameController.text = widget.initialGroup?.name ?? 'Ghr Ka loan!!';
    if (widget.initialCsvContent != null &&
        widget.initialCsvContent!.trim().isNotEmpty) {
      _csvContent = widget.initialCsvContent;
      _csvPasteController.text = widget.initialCsvContent!;
      _pickedFileName = widget.initialFileName ?? 'splitwise_export.csv';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runPreview();
      });
    }
  }

  @override
  void dispose() {
    _groupNameController.dispose();
    _csvPasteController.dispose();
    super.dispose();
  }

  String _formatSigned(double amount, String currency) {
    if (amount.abs() < 0.005) {
      return AmountDisplay.format(0.0, currency);
    }
    return '${amount >= 0 ? '+' : '-'}${AmountDisplay.format(amount.abs(), currency)}';
  }

  String _formatDateRange(DateTime? start, DateTime? end) {
    if (start == null && end == null) return '—';
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    if (start != null && end != null) return '${fmt(start)} to ${fmt(end)}';
    return fmt((start ?? end)!);
  }

  Future<void> _pickCsvFile() async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['csv', 'txt'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      String? content;
      if (file.bytes != null) {
        content = utf8.decode(file.bytes!, allowMalformed: true);
      } else if (file.path != null && file.path!.isNotEmpty) {
        content = await File(file.path!).readAsString();
      }
      if (content == null || content.trim().isEmpty) {
        if (mounted) {
          AppSnackbar.showError(
            context,
            'Selected CSV file appears empty or unreadable.',
          );
        }
        return;
      }
      setState(() {
        _csvContent = content;
        _csvPasteController.text = content!;
        _pickedFileName = file.name;
        _preview = null;
        _executeResult = null;
        _errorMessage = null;
        _manualMemberMappings.clear();
      });
      await _runPreview();
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Could not read CSV file: $e');
      }
    }
  }

  SplitwiseImportRequestPayload _buildPayload(String rawCsv) {
    return SplitwiseImportRequestPayload(
      csvContent: rawCsv,
      groupId: _selectedGroupId,
      groupName: _selectedGroupId == null
          ? _groupNameController.text.trim()
          : null,
      fileName: _pickedFileName,
      createGroupIfMissing: _createGroupIfMissing,
      simplifyDebts: _simplifyDebts,
      manualMemberMappings: Map<String, String>.from(_manualMemberMappings),
      skipDuplicateRows: _skipDuplicateRows,
    );
  }

  Future<void> _runPreview() async {
    final raw = (_showPasteInput ? _csvPasteController.text : _csvContent)
        ?.trim();
    if (raw == null || raw.isEmpty) {
      setState(() {
        _errorMessage = 'Select a Splitwise CSV file or paste CSV content first.';
      });
      return;
    }

    setState(() {
      _isPreviewing = true;
      _errorMessage = null;
      _executeResult = null;
    });

    try {
      final payload = _buildPayload(raw);
      final preview = widget.onPreviewOverride != null
          ? await widget.onPreviewOverride!(payload)
          : await Injection.groupRepository.previewSplitwiseImport(payload);
      if (!mounted) return;
      setState(() {
        _csvContent = raw;
        _preview = preview;
        _isPreviewing = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _isPreviewing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Failed to validate CSV import: $e';
        _isPreviewing = false;
      });
    }
  }

  Future<void> _executeImport() async {
    final preview = _preview;
    final raw = _csvContent?.trim();
    if (preview == null || !preview.canImport || raw == null || raw.isEmpty) {
      return;
    }

    setState(() {
      _isExecuting = true;
      _errorMessage = null;
    });

    try {
      final payload = _buildPayload(raw);
      final result = widget.onExecuteOverride != null
          ? await widget.onExecuteOverride!(payload)
          : await Injection.groupRepository.executeSplitwiseImport(payload);
      if (!mounted) return;
      setState(() {
        _executeResult = result;
        _isExecuting = false;
      });
      if (result.reconciliationPassed) {
        AppSnackbar.showSuccess(
          context,
          'Imported ${result.totalExpenseRecordsRepresented} expenses & ${result.totalPaymentRecordsRepresented} payments into ${result.groupName}.',
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _isExecuting = false;
      });
      AppSnackbar.showError(context, e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Import execution failed: $e';
        _isExecuting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(
            _executeResult != null && _executeResult!.reconciliationPassed,
          );
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.of(context).pop(
              _executeResult != null && _executeResult!.reconciliationPassed,
            ),
          ),
          title: const Text('Import Splitwise CSV'),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_executeResult != null) ...[
                _buildCompletedCard(context, _executeResult!, isDark, accent),
              ] else ...[
                _buildSourceCard(context, isDark, accent),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.negative(isDark).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AppColors.negative(
                          isDark,
                        ).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      _errorMessage!,
                      style: TextStyle(
                        color: AppColors.negative(isDark),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                if (_preview != null) ...[
                  const SizedBox(height: 14),
                  _buildPreviewSection(context, _preview!, isDark, accent),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSourceCard(BuildContext context, bool isDark, Color accent) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.upload_file_rounded, color: accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '1. Select CSV & Target Group',
                    style: AppTypography.titleMedium(
                      isDark,
                    ).copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Import historical expenses, settlements, and exact balances with preview reconciliation before saving.',
              style: AppTypography.bodySmall(isDark),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isPreviewing || _isExecuting
                        ? null
                        : _pickCsvFile,
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: Text(
                      _pickedFileName != null
                          ? _pickedFileName!
                          : 'Choose CSV File',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                TextButton(
                  onPressed: () {
                    setState(() => _showPasteInput = !_showPasteInput);
                  },
                  child: Text(_showPasteInput ? 'Hide Paste' : 'Paste CSV'),
                ),
              ],
            ),
            if (_showPasteInput) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _csvPasteController,
                maxLines: 5,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(
                  labelText: 'Splitwise CSV Content',
                  hintText: 'Date,Description,Category,Cost,Currency,...',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (widget.initialGroup != null)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(Icons.groups_rounded, size: 18, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Target group: ${widget.initialGroup!.name} (${widget.initialGroup!.currency})',
                        style: AppTypography.bodyMedium(
                          isDark,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              TextField(
                controller: _groupNameController,
                decoration: const InputDecoration(
                  labelText: 'Target Group Name',
                  hintText: 'Ghr Ka loan!!',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Create group if not found',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Only needed when the target group does not exist yet',
                  style: TextStyle(fontSize: 11.5),
                ),
                value: _createGroupIfMissing,
                onChanged: (v) {
                  setState(() {
                    _createGroupIfMissing = v;
                    _selectedGroupId = null;
                  });
                },
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: _isPreviewing || _isExecuting ? null : _runPreview,
                icon: _isPreviewing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.fact_check_outlined, size: 18),
                label: Text(_isPreviewing ? 'Validating...' : 'Preview Import'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewSection(
    BuildContext context,
    SplitwiseImportPreviewModel p,
    bool isDark,
    Color accent,
  ) {
    final posCol = AppColors.positive(isDark);
    final negCol = AppColors.negative(isDark);
    final warnCol = AppColors.warningCol(isDark);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Validation Errors & Group Resolution
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '2. Import Validation Preview',
                  style: AppTypography.titleMedium(
                    isDark,
                  ).copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                _kvRow(
                  'Target Group',
                  '${p.targetGroup.groupName} (${p.currency}) • ${p.targetGroup.mode}',
                  isDark,
                ),
                _kvRow(
                  'Date Range',
                  _formatDateRange(p.dateStart, p.dateEnd),
                  isDark,
                ),
                _kvRow(
                  'Expense Records',
                  '${p.expenseRowsCount} (${p.reconstructedExpenseCount} bills, ${p.adjustmentExpenseCount} historical adjustments)',
                  isDark,
                ),
                _kvRow('Payment Records', '${p.paymentRowsCount}', isDark),
                _kvRow(
                  'Total Expense Volume',
                  AmountDisplay.format(p.totalExpenseAmount, p.currency),
                  isDark,
                ),
                _kvRow(
                  'Total Payment Volume',
                  AmountDisplay.format(p.totalPaymentAmount, p.currency),
                  isDark,
                ),
                _kvRow(
                  'Invalid / Duplicate Rows',
                  '${p.invalidRows.length} invalid • ${p.duplicateRows.length} duplicates',
                  isDark,
                ),
                if (p.summaryRowFound)
                  _kvRow(
                    'Summary Row ("Total balance")',
                    'Verified & excluded from transactions',
                    isDark,
                  ),
                if (p.targetGroup.matchingGroups.length > 1) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: _selectedGroupId,
                    decoration: const InputDecoration(
                      labelText: 'Select Exact Matching Group',
                      border: OutlineInputBorder(),
                    ),
                    items: p.targetGroup.matchingGroups
                        .map(
                          (g) => DropdownMenuItem(
                            value: g.id,
                            child: Text(
                              '${g.name} (${g.baseCurrency}, ${g.memberCount} members)',
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      setState(() => _selectedGroupId = val);
                      _runPreview();
                    },
                  ),
                ],
                if (p.validationErrors.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  ...p.validationErrors.map(
                    (err) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline, size: 16, color: negCol),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              err,
                              style: TextStyle(color: negCol, fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (p.warnings.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...p.warnings.map(
                    (w) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: warnCol,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              w,
                              style: AppTypography.bodySmall(isDark),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Member Identity Mapping Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '3. Member Identity Mapping (Name-Based)',
                  style: AppTypography.titleMedium(
                    isDark,
                  ).copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                ...p.memberMappings.map((m) {
                  final statusColor = m.isMatched
                      ? posCol
                      : (m.isAmbiguous ? warnCol : negCol);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${m.csvName} -> ${m.targetFullName ?? m.status}',
                                style: AppTypography.bodyMedium(
                                  isDark,
                                ).copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                m.status,
                                style: TextStyle(
                                  color: statusColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          m.matchReason,
                          style: AppTypography.bodySmall(isDark),
                        ),
                        if (m.candidates.isNotEmpty && !m.isMatched) ...[
                          const SizedBox(height: 6),
                          DropdownButtonFormField<String>(
                            initialValue: _manualMemberMappings[m.csvName],
                            decoration: InputDecoration(
                              labelText: 'Resolve ${m.csvName}',
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                            items: m.candidates
                                .map(
                                  (c) => DropdownMenuItem(
                                    value: c.userId,
                                    child: Text(
                                      '${c.fullName} (${c.maskedEmail})',
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setState(
                                  () => _manualMemberMappings[m.csvName] = val,
                                );
                                _runPreview();
                              }
                            },
                          ),
                        ],
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Ambiguous Transactions (e.g., Line 61 Instamart)
        if (p.ambiguousTransactions.isNotEmpty) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ambiguous Rows Preserved as Historical Adjustments (${p.ambiguousTransactions.length})',
                    style: AppTypography.titleSmall(
                      isDark,
                    ).copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  ...p.ambiguousTransactions.map(
                    (a) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Line ${a.lineNumber} (${a.transactionDate ?? ''}) • ${a.description} (${a.cost != null ? AmountDisplay.format(a.cost!, a.currency ?? p.currency) : ''}): ${a.reason}',
                        style: AppTypography.bodySmall(isDark),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Before / After Balance Reconciliation Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '4. Before / After Balance Reconciliation',
                  style: AppTypography.titleMedium(
                    isDark,
                  ).copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                ...p.balanceReconciliation.map((r) {
                  final col = r.expectedAfterBalance >= 0 ? posCol : negCol;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                r.fullName,
                                style: AppTypography.bodyMedium(
                                  isDark,
                                ).copyWith(fontWeight: FontWeight.w700),
                              ),
                              Text(
                                'Before ${_formatSigned(r.beforeBalance, r.currency)} • Delta ${_formatSigned(r.csvDeltaBalance, r.currency)}',
                                style: AppTypography.bodySmall(isDark),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          _formatSigned(r.expectedAfterBalance, r.currency),
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: col,
                            fontSize: 13.5,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        ElevatedButton.icon(
          onPressed: (p.canImport && !_isExecuting && !_isPreviewing)
              ? _executeImport
              : null,
          style: ElevatedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          icon: _isExecuting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check_circle_outline_rounded),
          label: Text(
            _isExecuting
                ? 'Importing & Reconciling Ledger...'
                : 'Confirm & Import ${p.newRowsToImportCount} Transactions',
          ),
        ),
      ],
    );
  }

  Widget _buildCompletedCard(
    BuildContext context,
    SplitwiseImportExecuteModel res,
    bool isDark,
    Color accent,
  ) {
    final posCol = AppColors.positive(isDark);
    final negCol = AppColors.negative(isDark);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  res.reconciliationPassed
                      ? Icons.verified_rounded
                      : Icons.warning_amber_rounded,
                  color: res.reconciliationPassed ? posCol : negCol,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    res.reconciliationPassed
                        ? 'Import Verified & Reconciled'
                        : 'Import Completed with Reconciliation Warnings',
                    style: AppTypography.titleLarge(
                      isDark,
                    ).copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _kvRow('Group', '${res.groupName} (${res.currency})', isDark),
            _kvRow(
              'Expenses Represented',
              '${res.totalExpenseRecordsRepresented} (${res.importedExpenseCount} bills, ${res.importedAdjustmentCount} adjustments)',
              isDark,
            ),
            _kvRow(
              'Payments Represented',
              '${res.totalPaymentRecordsRepresented}',
              isDark,
            ),
            _kvRow(
              'Expense Volume',
              AmountDisplay.format(res.totalExpenseAmount, res.currency),
              isDark,
            ),
            _kvRow(
              'Payment Volume',
              AmountDisplay.format(res.totalPaymentAmount, res.currency),
              isDark,
            ),
            const Divider(height: 22),
            Text(
              'Final Reconciled Balances',
              style: AppTypography.titleSmall(
                isDark,
              ).copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            ...res.balanceReconciliation.map((r) {
              final bal = r.actualAfterBalance ?? r.expectedAfterBalance;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        r.fullName,
                        style: AppTypography.bodyMedium(
                          isDark,
                        ).copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      _formatSigned(bal, r.currency),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: bal >= 0 ? posCol : negCol,
                      ),
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Open Group Dashboard'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _kvRow(String label, String value, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 148,
            child: Text(
              label,
              style: AppTypography.bodySmall(isDark),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: AppTypography.bodyMedium(
                isDark,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
