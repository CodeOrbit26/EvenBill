import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/di/injection.dart';
import '../../core/services/data_export_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/feedback/app_snackbar.dart';

Future<void> showDataExportSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => const _DataExportSheet(),
  );
}

class _DataExportSheet extends StatefulWidget {
  const _DataExportSheet();

  @override
  State<_DataExportSheet> createState() => _DataExportSheetState();
}

class _DataExportSheetState extends State<_DataExportSheet> {
  bool _isPreparing = true;
  bool _isSavingFile = false;
  String? _errorMessage;
  Map<String, dynamic>? _exportData;
  String _prettyJson = '';

  @override
  void initState() {
    super.initState();
    _prepareExport();
  }

  Future<void> _prepareExport() async {
    setState(() {
      _isPreparing = true;
      _errorMessage = null;
    });
    try {
      final data = await Injection.authRepository.exportUserData().timeout(
        const Duration(seconds: 25),
      );
      if (!mounted) return;
      setState(() {
        _exportData = data;
        _prettyJson = DataExportService.formatPrettyJson(data);
        _isPreparing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPreparing = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _downloadOrShare({required bool csv}) async {
    if (_exportData == null || _isSavingFile) return;
    setState(() => _isSavingFile = true);
    try {
      String content;
      if (csv) {
        try {
          content = await Injection.authRepository
              .downloadUserExport(format: 'csv')
              .timeout(const Duration(seconds: 20));
          if (content.trim().isEmpty) {
            content = DataExportService.buildCsvFromExport(_exportData!);
          }
        } catch (_) {
          // Graceful fallback to deterministic client serializer for loaded export payload
          content = DataExportService.buildCsvFromExport(_exportData!);
        }
      } else {
        content = _prettyJson;
      }

      final filename = csv
          ? 'evenbill-data-export.csv'
          : 'evenbill-data-export.json';
      await DataExportService.saveAndShareFile(
        filename: filename,
        content: content,
        mimeType: csv ? 'text/csv' : 'application/json',
        subject: csv
            ? 'EvenBill Ledger Export (CSV)'
            : 'EvenBill Data Export (JSON)',
      );
      if (mounted) {
        AppSnackbar.showSuccess(
          context,
          csv
              ? 'CSV export ready to save or share.'
              : 'JSON export ready to save or share.',
        );
      }
    } catch (e) {
      if (mounted) {
        AppSnackbar.showError(context, 'Could not export file: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isSavingFile = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? AppColors.darkCard : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final accent = AppColors.accent(isDark);

    final groupsCount = (_exportData?['groups'] as List?)?.length ?? 0;
    final expensesCount = (_exportData?['expenses'] as List?)?.length ?? 0;
    final settlementsCount =
        (_exportData?['settlements'] as List?)?.length ?? 0;
    final receiptsCount = (_exportData?['receipts'] as List?)?.length ?? 0;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 24, 12, 12),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.download_for_offline_rounded, color: accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Export Your Data',
                      style: AppTypography.titleLarge(isDark),
                    ),
                    Text(
                      _isPreparing
                          ? 'Preparing your personal archive...'
                          : (_errorMessage != null
                                ? 'Export interrupted'
                                : 'Export ready • JSON & CSV'),
                      style: AppTypography.bodyMedium(isDark)
                          .copyWith(fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
                tooltip: 'Close',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (_isPreparing)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Column(
                  children: [
                    CircularProgressIndicator(color: accent),
                    const SizedBox(height: 14),
                    Text(
                      'Gathering profile, groups, expenses, settlements, and receipts...',
                      textAlign: TextAlign.center,
                      style: AppTypography.bodyMedium(isDark),
                    ),
                  ],
                ),
              ),
            )
          else if (_errorMessage != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.negative(isDark).withValues(alpha: 0.08),
                borderRadius: AppRadius.roundedMd,
                border: Border.all(
                  color: AppColors.negative(isDark).withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        color: AppColors.negative(isDark),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Unable to prepare export',
                          style: AppTypography.titleLarge(isDark)
                              .copyWith(fontSize: 15),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _errorMessage!,
                    style: AppTypography.bodyMedium(isDark)
                        .copyWith(fontSize: 12.5),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _prepareExport,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Retry Export'),
                    ),
                  ),
                ],
              ),
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _CountChip(label: '$groupsCount Groups', isDark: isDark),
                _CountChip(label: '$expensesCount Expenses', isDark: isDark),
                _CountChip(
                  label: '$settlementsCount Settlements',
                  isDark: isDark,
                ),
                _CountChip(label: '$receiptsCount Receipts', isDark: isDark),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 190),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: (isDark
                    ? AppColors.darkBackground
                    : AppColors.warmBackground),
                borderRadius: AppRadius.roundedMd,
                border: Border.all(color: border),
              ),
              child: SingleChildScrollView(
                child: Text(
                  _prettyJson.length > 1500
                      ? '${_prettyJson.substring(0, 1500)}\n...'
                      : _prettyJson,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: isDark
                        ? AppColors.darkTextSecondary
                        : AppColors.lightTextSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    key: const Key('export_save_json_button'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 12,
                      ),
                    ),
                    onPressed: _isSavingFile
                        ? null
                        : () => _downloadOrShare(csv: false),
                    icon: const Icon(Icons.download_rounded, size: 17),
                    label: const Text(
                      'Save JSON',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('export_save_csv_button'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 12,
                      ),
                    ),
                    onPressed: _isSavingFile
                        ? null
                        : () => _downloadOrShare(csv: true),
                    icon: const Icon(Icons.table_chart_outlined, size: 17),
                    label: const Text(
                      'Save CSV',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                key: const Key('export_copy_json_button'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: _prettyJson));
                  if (mounted) {
                    AppSnackbar.showSuccess(
                      context,
                      'Export JSON copied to clipboard.',
                    );
                  }
                },
                icon: const Icon(Icons.copy_rounded, size: 17),
                label: const Text('Copy JSON to Clipboard'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  final String label;
  final bool isDark;

  const _CountChip({required this.label, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkBackground : AppColors.warmBackground,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: isDark
              ? AppColors.darkTextPrimary
              : AppColors.lightTextPrimary,
        ),
      ),
    );
  }
}
