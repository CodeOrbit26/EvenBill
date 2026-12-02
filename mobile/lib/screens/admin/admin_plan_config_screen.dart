import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/admin_models.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import 'admin_ui_helpers.dart';

class AdminPlanConfigScreen extends StatefulWidget {
  final VoidCallback? onConfigUpdated;

  const AdminPlanConfigScreen({super.key, this.onConfigUpdated});

  @override
  State<AdminPlanConfigScreen> createState() => _AdminPlanConfigScreenState();
}

class _AdminPlanConfigScreenState extends State<AdminPlanConfigScreen> {
  static const List<Map<String, String>> _featureLabels = [
    {'key': 'RECEIPT_OCR', 'label': 'Receipt OCR Scanning'},
    {'key': 'CROSS_GROUP_SIMPLIFICATION', 'label': 'Cross-Group Simplification'},
    {'key': 'SEARCH_AND_FILTER', 'label': 'Advanced Search & Filter'},
    {'key': 'SAVED_SPLIT_TEMPLATES', 'label': 'Saved Split Templates'},
    {'key': 'AD_FREE', 'label': 'Ad-Free Workspace'},
    {'key': 'BANK_IMPORT', 'label': 'Open Banking Transaction Import'},
    {'key': 'ADVANCED_ANALYTICS_EXPORT', 'label': 'Analytics & Spending Charts'},
    {'key': 'RECURRING_EXPENSES', 'label': 'Recurring Expenses'},
    {'key': 'MULTI_CURRENCY_CONVERSION', 'label': 'Multi-Currency Conversion'},
  ];

  static const List<Map<String, String>> _allPresets = [
    {'key': '30d', 'label': '30 Days'},
    {'key': '90d', 'label': '90 Days'},
    {'key': '1y', 'label': '1 Year'},
    {'key': 'lifetime', 'label': 'Lifetime'},
    {'key': '7d', 'label': '7 Days'},
    {'key': '180d', 'label': '180 Days'},
  ];

  PlanConfigurationModel? _config;
  bool _isLoading = true;
  bool _isSaving = false;
  String? _error;

  final TextEditingController _freeLimitCtrl = TextEditingController();
  final TextEditingController _proLimitCtrl = TextEditingController();
  final TextEditingController _freeOcrCtrl = TextEditingController();
  final TextEditingController _monthlyUsdCtrl = TextEditingController();
  final TextEditingController _annualUsdCtrl = TextEditingController();

  bool _proUnlimited = true;
  Map<String, bool> _freeFeatures = {};
  Map<String, bool> _proFeatures = {};
  String _defaultPreset = '30d';
  List<String> _enabledPresets = ['30d', '90d', '1y', 'lifetime'];

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void dispose() {
    _freeLimitCtrl.dispose();
    _proLimitCtrl.dispose();
    _freeOcrCtrl.dispose();
    _monthlyUsdCtrl.dispose();
    _annualUsdCtrl.dispose();
    super.dispose();
  }

  void _applyConfig(PlanConfigurationModel cfg) {
    _config = cfg;
    _freeLimitCtrl.text = cfg.freeDailyExpenseLimitInr.toStringAsFixed(0);
    _proUnlimited = cfg.proDailyExpenseLimitInr == null;
    _proLimitCtrl.text = cfg.proDailyExpenseLimitInr != null
        ? cfg.proDailyExpenseLimitInr!.toStringAsFixed(0)
        : '';
    _freeOcrCtrl.text = cfg.freeOcrLimitMonthly.toString();
    _monthlyUsdCtrl.text = cfg.proPriceMonthlyUsd.toStringAsFixed(2);
    _annualUsdCtrl.text = cfg.proPriceAnnualUsd.toStringAsFixed(2);
    _freeFeatures = Map<String, bool>.from(cfg.freeFeatures);
    _proFeatures = Map<String, bool>.from(cfg.proFeatures);
    _defaultPreset = cfg.defaultGrantDurationPreset;
    _enabledPresets = List<String>.from(cfg.durationPresets);
  }

  Future<void> _loadConfig() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final cfg = await Injection.adminRepository.getPlanConfiguration();
      if (!mounted) return;
      setState(() {
        _applyConfig(cfg);
        _isLoading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load plan configuration: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _confirmAndSave() async {
    final freeLimit = double.tryParse(_freeLimitCtrl.text.trim());
    if (freeLimit == null || freeLimit < 0 || freeLimit > 1000000) {
      AppSnackbar.showError(
        context,
        'Enter a valid Free daily INR limit between 0 and 1,000,000.',
      );
      return;
    }

    double? proLimit;
    if (!_proUnlimited) {
      proLimit = double.tryParse(_proLimitCtrl.text.trim());
      if (proLimit == null || proLimit <= 0 || proLimit > 10000000) {
        AppSnackbar.showError(
          context,
          'Enter a valid positive Pro daily INR limit or enable Unlimited.',
        );
        return;
      }
    }

    final freeOcr = int.tryParse(_freeOcrCtrl.text.trim());
    if (freeOcr == null || freeOcr < 0 || freeOcr > 1000) {
      AppSnackbar.showError(
        context,
        'Enter a valid Free monthly OCR limit (0 - 1000).',
      );
      return;
    }

    final monthlyUsd = double.tryParse(_monthlyUsdCtrl.text.trim());
    final annualUsd = double.tryParse(_annualUsdCtrl.text.trim());
    if (monthlyUsd == null ||
        monthlyUsd <= 0 ||
        annualUsd == null ||
        annualUsd <= 0) {
      AppSnackbar.showError(context, 'Enter valid positive Pro USD prices.');
      return;
    }

    final presetsToSave = _enabledPresets.contains(_defaultPreset)
        ? List<String>.from(_enabledPresets)
        : <String>[_defaultPreset, ..._enabledPresets];

    final reason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ConfigConfirmDialog(
        freeLimit: freeLimit,
        proLimit: proLimit,
        defaultPreset: _defaultPreset,
      ),
    );
    if (reason == null || !mounted) return;

    setState(() => _isSaving = true);
    try {
      final result = await Injection.adminRepository.updatePlanConfiguration(
        freeDailyExpenseLimitInr: freeLimit,
        proDailyExpenseLimitInr: proLimit,
        freeOcrLimitMonthly: freeOcr,
        proOcrLimitMonthly: _config?.proOcrLimitMonthly,
        freeFeatures: _freeFeatures,
        proFeatures: _proFeatures,
        defaultGrantDurationPreset: _defaultPreset,
        durationPresets: presetsToSave,
        proPriceMonthlyUsd: monthlyUsd,
        proPriceAnnualUsd: annualUsd,
        reason: reason,
      );
      if (!mounted) return;
      setState(() {
        _applyConfig(result.configuration);
        _isSaving = false;
      });
      widget.onConfigUpdated?.call();
      AppSnackbar.showSuccess(context, result.message);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      AppSnackbar.showError(context, e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      AppSnackbar.showError(context, 'Failed to save configuration: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cfg = _config;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Subscription Configuration'),
        actions: [
          IconButton(
            tooltip: 'Reload configuration',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _isLoading || _isSaving ? null : _loadConfig,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && cfg == null
              ? ErrorStateView(
                  title: 'Unable to Load Plan Configuration',
                  message: _error!,
                  onRetry: _loadConfig,
                )
              : ListView(
                  padding: AppSpacing.screenPadding,
                  children: [
                    if (cfg?.updatedByEmail != null) ...[
                      Card(
                        child: Padding(
                          padding: AppSpacing.cardPadding,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AdminInfoRow(
                                label: 'Last Updated By',
                                value: cfg!.updatedByEmail!,
                              ),
                              AdminInfoRow(
                                label: 'Updated At',
                                value: formatAdminDateTime(cfg.updatedAt),
                              ),
                              if (cfg.lastUpdateReason != null)
                                AdminInfoRow(
                                  label: 'Last Reason',
                                  value: cfg.lastUpdateReason!,
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                    ],

                    Text(
                      'Daily Expense Limits (INR)',
                      style: AppTypography.labelLarge(isDark),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Card(
                      child: Padding(
                        padding: AppSpacing.cardPadding,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextField(
                              controller: _freeLimitCtrl,
                              enabled: !_isSaving,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Free Daily Expense Limit (₹ INR)',
                                helperText: 'Default baseline is ₹1,500 INR',
                                border: OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 12),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _proUnlimited,
                              onChanged: _isSaving
                                  ? null
                                  : (val) => setState(() => _proUnlimited = val),
                              title: const Text(
                                'Unlimited Pro Daily Expenses',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Disable to set an explicit daily INR cap for Pro',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            if (!_proUnlimited) ...[
                              const SizedBox(height: 8),
                              TextField(
                                controller: _proLimitCtrl,
                                enabled: !_isSaving,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                  decimal: true,
                                ),
                                decoration: const InputDecoration(
                                  labelText: 'Pro Daily Expense Limit (₹ INR)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    Text(
                      'Subscription Duration & Quota Defaults',
                      style: AppTypography.labelLarge(isDark),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Card(
                      child: Padding(
                        padding: AppSpacing.cardPadding,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Default Admin Grant Duration',
                              style: AppTypography.titleSmall(isDark),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: _allPresets.map((p) {
                                final key = p['key']!;
                                return ChoiceChip(
                                  label: Text(p['label']!),
                                  selected: _defaultPreset == key,
                                  onSelected: _isSaving
                                      ? null
                                      : (_) {
                                          setState(() {
                                            _defaultPreset = key;
                                            if (!_enabledPresets.contains(key)) {
                                              _enabledPresets.add(key);
                                            }
                                          });
                                        },
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _freeOcrCtrl,
                              enabled: !_isSaving,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: 'Free Monthly OCR Allowance',
                                border: OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _monthlyUsdCtrl,
                                    enabled: !_isSaving,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    decoration: const InputDecoration(
                                      labelText: 'Pro Monthly (USD)',
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: TextField(
                                    controller: _annualUsdCtrl,
                                    enabled: !_isSaving,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    decoration: const InputDecoration(
                                      labelText: 'Pro Annual (USD)',
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    Text(
                      'Free-Plan Feature Availability',
                      style: AppTypography.labelLarge(isDark),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Card(
                      child: Column(
                        children: [
                          for (int i = 0; i < _featureLabels.length; i++) ...[
                            if (i > 0) const Divider(height: 1),
                            SwitchListTile(
                              value: _freeFeatures[_featureLabels[i]['key']] ??
                                  false,
                              onChanged: _isSaving
                                  ? null
                                  : (val) => setState(() {
                                        _freeFeatures[_featureLabels[i]
                                            ['key']!] = val;
                                      }),
                              title: Text(
                                _featureLabels[i]['label']!,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),

                    Text(
                      'Pro-Plan Feature Availability',
                      style: AppTypography.labelLarge(isDark),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Card(
                      child: Column(
                        children: [
                          for (int i = 0; i < _featureLabels.length; i++) ...[
                            if (i > 0) const Divider(height: 1),
                            SwitchListTile(
                              value:
                                  _proFeatures[_featureLabels[i]['key']] ?? true,
                              onChanged: _isSaving
                                  ? null
                                  : (val) => setState(() {
                                        _proFeatures[_featureLabels[i]
                                            ['key']!] = val;
                                      }),
                              title: Text(
                                _featureLabels[i]['label']!,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),

                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.accent(isDark),
                          foregroundColor: AppColors.onAccent(isDark),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: _isSaving ? null : _confirmAndSave,
                        icon: _isSaving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.save_rounded),
                        label: const Text(
                          'Save Plan Configuration',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(height: 28),
                  ],
                ),
    );
  }
}

class _ConfigConfirmDialog extends StatefulWidget {
  final double freeLimit;
  final double? proLimit;
  final String defaultPreset;

  const _ConfigConfirmDialog({
    required this.freeLimit,
    this.proLimit,
    required this.defaultPreset,
  });

  @override
  State<_ConfigConfirmDialog> createState() => _ConfigConfirmDialogState();
}

class _ConfigConfirmDialogState extends State<_ConfigConfirmDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();
  bool _confirmed = false;
  String? _error;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Text('Apply Server Plan Configuration?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Free daily cap: ₹${widget.freeLimit.toStringAsFixed(0)} INR\n'
              'Pro daily cap: ${widget.proLimit == null ? "Unlimited" : "₹${widget.proLimit!.toStringAsFixed(0)} INR"}\n'
              'Default manual duration: ${widget.defaultPreset}',
              style: AppTypography.bodySmall(isDark),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reasonCtrl,
              maxLength: 300,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Administrative Reason (Required)',
                hintText: 'e.g. Updated holiday Pro campaign cap',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _confirmed,
              onChanged: (v) => setState(() {
                _confirmed = v ?? false;
                _error = null;
              }),
              title: Text(
                'Confirm server-side plan update and record audit log entry',
                style: AppTypography.bodySmall(isDark).copyWith(
                  color: AppColors.textPrimaryCol(isDark),
                ),
              ),
            ),
            if (_error != null)
              Text(
                _error!,
                style: AppTypography.bodySmall(isDark).copyWith(
                  color: AppColors.negative(isDark),
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final clean = _reasonCtrl.text.trim();
            if (clean.length < 3) {
              setState(() {
                _error = 'Enter a reason (at least 3 characters).';
              });
              return;
            }
            if (!_confirmed) {
              setState(() {
                _error = 'Confirm changes before saving.';
              });
              return;
            }
            Navigator.of(context).pop(clean);
          },
          child: const Text('Apply Configuration'),
        ),
      ],
    );
  }
}

