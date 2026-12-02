import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/feedback/empty_state_view.dart';
import '../../core/widgets/feedback/error_state_view.dart';
import '../../core/widgets/feedback/loading_skeleton.dart';
import '../../core/di/injection.dart';
import '../../core/models/spending_insights_model.dart';
import '../../core/models/entitlement_model.dart';
import '../subscription/pro_paywall_screen.dart';

class SpendingInsightsScreen extends StatefulWidget {
  final String? groupId;
  final String? initialCurrency;
  final VoidCallback onBack;

  const SpendingInsightsScreen({
    super.key,
    this.groupId,
    this.initialCurrency,
    required this.onBack,
  });

  @override
  State<SpendingInsightsScreen> createState() => _SpendingInsightsScreenState();
}

class _SpendingInsightsScreenState extends State<SpendingInsightsScreen> {
  bool _isLoading = true;
  SpendingInsightsModel? _insights;
  EntitlementModel? _entitlements;
  late String _selectedCurrency;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _selectedCurrency =
        widget.initialCurrency ??
        (Injection.currencyPreference.hasExplicitUserCurrency
            ? Injection.currencyPreference.current
            : 'USD');
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    const timeout = Duration(seconds: 22);
    try {
      if ((widget.initialCurrency == null ||
              widget.initialCurrency!.trim().isEmpty) &&
          Injection.currencyPreference.hasExplicitUserCurrency) {
        _selectedCurrency = await Injection.currencyPreference.load();
      }
      final entitlementsFuture = Injection.subscriptionRepository
          .getEntitlements()
          .timeout(timeout)
          .then<EntitlementModel?>((v) => v)
          .catchError((_) => Injection.dataCache.cachedEntitlement);
      final insightsFuture = Injection.proRepository
          .getSpendingInsights(
            groupId: widget.groupId,
            currency: _selectedCurrency,
          )
          .timeout(timeout);

      final results = await Future.wait([entitlementsFuture, insightsFuture]);

      if (mounted) {
        final ent = results[0] as EntitlementModel?;
        final insights = results[1] as SpendingInsightsModel;
        setState(() {
          _entitlements =
              ent ??
              EntitlementModel(
                plan: insights.isPro ? 'PRO' : 'FREE',
                isPro: insights.isPro,
              );
          _insights = insights;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        String message = 'Unable to load insights right now. Please try again.';
        if (e is TimeoutException) {
          message = 'Request timed out while loading spending insights.';
        } else if (e is ApiException) {
          if (e.isAuthError) {
            message = 'Session expired. Please sign in again.';
          } else if (e.isConnectionError) {
            message = 'Connection error. Check your network and try again.';
          } else if (e.message.trim().isNotEmpty) {
            message = e.message;
          }
        }
        setState(() {
          _errorMessage = message;
          _isLoading = false;
        });
      }
    }
  }

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => ProPaywallScreen(
          onBack: () => Navigator.of(context).pop(),
          onUpgradeSuccess: () {
            _loadData();
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isPro = _entitlements?.isPro ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Spending & Category Insights'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.currency_exchange_rounded),
            tooltip: 'Change Currency',
            initialValue: _selectedCurrency,
            onSelected: (curr) {
              setState(() => _selectedCurrency = curr);
              _loadData();
            },
            itemBuilder: (context) => CurrencyConstants.supportedCurrencies
                .map(
                  (c) => PopupMenuItem<String>(
                    value: c.code,
                    child: Text('${c.code} (${c.symbol.trim()})'),
                  ),
                )
                .toList(),
          ),
        ],
      ),
      body: SafeArea(
        child: _isLoading
            ? ShimmerScope(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  children: const [
                    SyncingProgressStrip(label: 'Loading spending insights...'),
                    SizedBox(height: AppSpacing.md),
                    LoadingSkeleton(
                      width: double.infinity,
                      height: 110,
                      borderRadius: AppRadius.roundedMd,
                    ),
                    SizedBox(height: AppSpacing.md),
                    ExpenseListSkeleton(itemCount: 3),
                  ],
                ),
              )
            : _errorMessage != null
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  const SizedBox(height: 40),
                  ErrorStateView(
                    title: 'Failed to load insights',
                    message: _errorMessage!,
                    onRetry: _loadData,
                  ),
                ],
              )
            : (_insights != null &&
                  _insights!.totalExpensesCount == 0 &&
                  _insights!.categories.isEmpty &&
                  _insights!.monthlyTrend.isEmpty)
            ? RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    if (!isPro) _buildProBanner(context),
                    _buildSummaryCards(context),
                    const SizedBox(height: AppSpacing.lg),
                    const EmptyStateView(
                      icon: Icons.insights_outlined,
                      title: 'No Spending Data Yet',
                      description: 'Record expenses in this currency to view category breakdowns and monthly trends.',
                    ),
                  ],
                ),
              )
            : RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  children: [
                    if (!isPro) _buildProBanner(context),
                    _buildSummaryCards(context),
                    const SizedBox(height: AppSpacing.lg),
                    _buildCategoryBreakdown(context),
                    const SizedBox(height: AppSpacing.lg),
                    _buildMonthlyTrend(context),
                    if (_insights?.groupBreakdown.isNotEmpty ?? false) ...[
                      const SizedBox(height: AppSpacing.lg),
                      _buildGroupBreakdown(context),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildProBanner(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : null,
        gradient: isDark
            ? null
            : LinearGradient(
                colors: [
                  AppColors.primaryForest.withValues(alpha: 0.9),
                  AppColors.secondaryEvergreen.withValues(alpha: 0.9),
                ],
              ),
        border: isDark ? Border.all(color: AppColors.darkBorder) : null,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkAccentSubtle
                      : AppColors.mintAccent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'PRO FEATURE',
                  style: AppTypography.labelSmall(isDark).copyWith(
                    color: isDark
                        ? AppColors.darkAccent
                        : AppColors.primaryText,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Unlock Complete Insights',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleSmall(isDark).copyWith(
                    color: isDark ? AppColors.darkTextPrimary : Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Get unlimited category distribution, monthly historical spending trend graphs, and audit exports with EvenBill Pro.',
            style: AppTypography.bodySmall(isDark).copyWith(
              color: isDark
                  ? AppColors.darkTextSecondary
                  : Colors.white.withValues(alpha: 0.9),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          PrimaryButton(label: 'Upgrade to Pro', onPressed: _openPaywall),
        ],
      ),
    );
  }

  Widget _buildSummaryCards(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insights = _insights;
    final personalShare = insights?.totalSpentPersonalShare ?? 0.0;
    final totalPaid = insights?.totalPaidByUser ?? 0.0;
    final count = insights?.totalExpensesCount ?? 0;

    return Row(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: AppColors.cardBg(isDark),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.borderCol(isDark)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your Net Spending',
                  style: AppTypography.labelSmall(isDark),
                ),
                const SizedBox(height: AppSpacing.xs),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '$_selectedCurrency ${personalShare.toStringAsFixed(2)}',
                    style: AppTypography.headlineSmall(isDark).copyWith(
                      fontWeight: FontWeight.bold,
                      color: AppColors.accent(isDark),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '$count expenses tracked',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySmall(isDark),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: AppColors.cardBg(isDark),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.borderCol(isDark)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Total Paid by You',
                  style: AppTypography.labelSmall(isDark),
                ),
                const SizedBox(height: AppSpacing.xs),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '$_selectedCurrency ${totalPaid.toStringAsFixed(2)}',
                    style: AppTypography.headlineSmall(isDark).copyWith(
                      fontWeight: FontWeight.bold,
                      color: isDark
                          ? AppColors.darkAccent
                          : AppColors.secondaryEvergreen,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Upfront payments',
                  style: AppTypography.bodySmall(isDark),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCategoryBreakdown(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final categories = _insights?.categories ?? [];

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.cardBg(isDark),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.borderCol(isDark)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Spending by Category',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleMedium(isDark)
                      .copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.pie_chart_rounded,
                color: isDark
                    ? AppColors.darkAccent
                    : AppColors.secondaryEvergreen,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (categories.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Center(
                child: Text(
                  'No expenses recorded for this selection.',
                  style: AppTypography.bodySmall(isDark),
                ),
              ),
            )
          else
            ...categories.map((c) => _buildCategoryRow(context, c)),
        ],
      ),
    );
  }

  Widget _buildCategoryRow(BuildContext context, CategorySpendingModel cat) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = _getCategoryColor(cat.category, isDark: isDark);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text(
                        cat.category,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodyMedium(isDark)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      '(${cat.expenseCount})',
                      style: AppTypography.bodySmall(isDark),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$_selectedCurrency ${cat.totalAmount.toStringAsFixed(2)} (${cat.percentage.toStringAsFixed(1)}%)',
                style: AppTypography.bodyMedium(isDark)
                    .copyWith(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (cat.percentage / 100).clamp(0.0, 1.0),
              backgroundColor: AppColors.dividerCol(isDark),
              color: color,
              minHeight: 6,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonthlyTrend(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final trends = _insights?.monthlyTrend ?? [];

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.cardBg(isDark),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.borderCol(isDark)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Monthly Spending Timeline',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleMedium(isDark)
                      .copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.bar_chart_rounded, color: AppColors.accent(isDark)),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (trends.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Center(
                child: Text(
                  'No historical monthly trends available.',
                  style: AppTypography.bodySmall(isDark),
                ),
              ),
            )
          else
            ...trends.map(
              (m) => Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      m.month,
                      style: AppTypography.bodyMedium(isDark)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                    Text(
                      '$_selectedCurrency ${m.totalAmount.toStringAsFixed(2)}',
                      style: AppTypography.bodyMedium(isDark)
                          .copyWith(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGroupBreakdown(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final groups = _insights?.groupBreakdown ?? [];

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.cardBg(isDark),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.borderCol(isDark)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Spending by Group',
            style: AppTypography.titleMedium(isDark)
                .copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: AppSpacing.sm),
          ...groups.map(
            (g) => Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      g.groupName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(isDark),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$_selectedCurrency ${g.totalAmount.toStringAsFixed(2)} (${g.percentage.toStringAsFixed(1)}%)',
                    style: AppTypography.bodySmall(isDark)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color _getCategoryColor(String cat, {bool isDark = false}) {
    switch (cat.toUpperCase()) {
      case 'GROCERIES':
        return AppColors.positive(isDark);
      case 'DINING OUT':
      case 'DINING':
        return Colors.deepOrange;
      case 'UTILITIES':
        return AppColors.infoCol(isDark);
      case 'ENTERTAINMENT':
        return Colors.purpleAccent;
      case 'TRANSPORTATION':
        return AppColors.warningCol(isDark);
      case 'TRIP':
        return Colors.teal;
      default:
        return isDark ? AppColors.darkAccent : AppColors.secondaryEvergreen;
    }
  }
}
