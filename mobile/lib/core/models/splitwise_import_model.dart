double _parseDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0.0;
}

class SplitwiseImportRequestPayload {
  final String csvContent;
  final String? groupId;
  final String? groupName;
  final String? fileName;
  final bool createGroupIfMissing;
  final bool simplifyDebts;
  final Map<String, String> manualMemberMappings;
  final bool skipDuplicateRows;

  const SplitwiseImportRequestPayload({
    required this.csvContent,
    this.groupId,
    this.groupName,
    this.fileName,
    this.createGroupIfMissing = false,
    this.simplifyDebts = true,
    this.manualMemberMappings = const {},
    this.skipDuplicateRows = true,
  });

  Map<String, dynamic> toJson() {
    return {
      'csv_content': csvContent,
      if (groupId != null && groupId!.trim().isNotEmpty) 'group_id': groupId,
      if (groupName != null && groupName!.trim().isNotEmpty)
        'group_name': groupName!.trim(),
      if (fileName != null && fileName!.trim().isNotEmpty)
        'file_name': fileName!.trim(),
      'create_group_if_missing': createGroupIfMissing,
      'simplify_debts': simplifyDebts,
      'manual_member_mappings': manualMemberMappings,
      'skip_duplicate_rows': skipDuplicateRows,
    };
  }
}

class ImportMemberCandidateModel {
  final String userId;
  final String fullName;
  final String maskedEmail;
  final bool isAuthenticatedUser;
  final String source;

  const ImportMemberCandidateModel({
    required this.userId,
    required this.fullName,
    required this.maskedEmail,
    this.isAuthenticatedUser = false,
    this.source = '',
  });

  factory ImportMemberCandidateModel.fromJson(Map<String, dynamic> json) {
    return ImportMemberCandidateModel(
      userId: json['user_id']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? '',
      maskedEmail: json['masked_email']?.toString() ?? '',
      isAuthenticatedUser: json['is_authenticated_user'] == true,
      source: json['source']?.toString() ?? '',
    );
  }
}

class ImportMemberMappingModel {
  final String csvName;
  final String normalizedName;
  final String status;
  final String? targetUserId;
  final String? targetFullName;
  final String matchReason;
  final bool matchedViaDifferentEmail;
  final List<ImportMemberCandidateModel> candidates;

  const ImportMemberMappingModel({
    required this.csvName,
    required this.normalizedName,
    required this.status,
    this.targetUserId,
    this.targetFullName,
    required this.matchReason,
    this.matchedViaDifferentEmail = false,
    this.candidates = const [],
  });

  bool get isMatched => status == 'MATCHED';
  bool get isAmbiguous => status == 'AMBIGUOUS';

  factory ImportMemberMappingModel.fromJson(Map<String, dynamic> json) {
    return ImportMemberMappingModel(
      csvName: json['csv_name']?.toString() ?? '',
      normalizedName: json['normalized_name']?.toString() ?? '',
      status: json['status']?.toString() ?? 'MISSING',
      targetUserId: json['target_user_id']?.toString(),
      targetFullName: json['target_full_name']?.toString(),
      matchReason: json['match_reason']?.toString() ?? '',
      matchedViaDifferentEmail: json['matched_via_different_email'] == true,
      candidates: (json['candidates'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (c) => ImportMemberCandidateModel.fromJson(
              Map<String, dynamic>.from(c),
            ),
          )
          .toList(),
    );
  }
}

class ImportRowDiagnosticModel {
  final int lineNumber;
  final int? sourceRowIndex;
  final String? transactionDate;
  final String description;
  final String category;
  final double? cost;
  final String? currency;
  final String issueType;
  final String reason;
  final Map<String, double> contributions;

  const ImportRowDiagnosticModel({
    required this.lineNumber,
    this.sourceRowIndex,
    this.transactionDate,
    required this.description,
    this.category = '',
    this.cost,
    this.currency,
    required this.issueType,
    required this.reason,
    this.contributions = const {},
  });

  factory ImportRowDiagnosticModel.fromJson(Map<String, dynamic> json) {
    final rawContribs =
        json['contributions'] as Map<String, dynamic>? ?? const {};
    return ImportRowDiagnosticModel(
      lineNumber: (json['line_number'] as num?)?.toInt() ?? 0,
      sourceRowIndex: (json['source_row_index'] as num?)?.toInt(),
      transactionDate: json['transaction_date']?.toString(),
      description: json['description']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      cost: json['cost'] != null ? _parseDouble(json['cost']) : null,
      currency: json['currency']?.toString(),
      issueType: json['issue_type']?.toString() ?? '',
      reason: json['reason']?.toString() ?? '',
      contributions: rawContribs.map(
        (k, v) => MapEntry(k, _parseDouble(v)),
      ),
    );
  }
}

class MemberBalanceReconciliationModel {
  final String csvName;
  final String? userId;
  final String fullName;
  final String currency;
  final double beforeBalance;
  final double csvDeltaBalance;
  final double expectedAfterBalance;
  final double? actualAfterBalance;
  final double? summaryRowBalance;
  final double? difference;
  final bool? matchesSummaryRow;

  const MemberBalanceReconciliationModel({
    required this.csvName,
    this.userId,
    required this.fullName,
    required this.currency,
    required this.beforeBalance,
    required this.csvDeltaBalance,
    required this.expectedAfterBalance,
    this.actualAfterBalance,
    this.summaryRowBalance,
    this.difference,
    this.matchesSummaryRow,
  });

  factory MemberBalanceReconciliationModel.fromJson(Map<String, dynamic> json) {
    return MemberBalanceReconciliationModel(
      csvName: json['csv_name']?.toString() ?? '',
      userId: json['user_id']?.toString(),
      fullName: json['full_name']?.toString() ?? '',
      currency: json['currency']?.toString() ?? 'INR',
      beforeBalance: _parseDouble(json['before_balance']),
      csvDeltaBalance: _parseDouble(json['csv_delta_balance']),
      expectedAfterBalance: _parseDouble(json['expected_after_balance']),
      actualAfterBalance: json['actual_after_balance'] != null
          ? _parseDouble(json['actual_after_balance'])
          : null,
      summaryRowBalance: json['summary_row_balance'] != null
          ? _parseDouble(json['summary_row_balance'])
          : null,
      difference: json['difference'] != null
          ? _parseDouble(json['difference'])
          : null,
      matchesSummaryRow: json['matches_summary_row'] as bool?,
    );
  }
}

class MatchingGroupOptionModel {
  final String id;
  final String name;
  final String baseCurrency;
  final int memberCount;

  const MatchingGroupOptionModel({
    required this.id,
    required this.name,
    required this.baseCurrency,
    required this.memberCount,
  });

  factory MatchingGroupOptionModel.fromJson(Map<String, dynamic> json) {
    return MatchingGroupOptionModel(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      baseCurrency: json['base_currency']?.toString() ?? 'INR',
      memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class SplitwiseImportTargetGroupPreviewModel {
  final String mode;
  final String? groupId;
  final String groupName;
  final String currency;
  final int existingMemberCount;
  final List<MatchingGroupOptionModel> matchingGroups;
  final String message;

  const SplitwiseImportTargetGroupPreviewModel({
    required this.mode,
    this.groupId,
    required this.groupName,
    required this.currency,
    this.existingMemberCount = 0,
    this.matchingGroups = const [],
    this.message = '',
  });

  factory SplitwiseImportTargetGroupPreviewModel.fromJson(
    Map<String, dynamic> json,
  ) {
    return SplitwiseImportTargetGroupPreviewModel(
      mode: json['mode']?.toString() ?? 'UNRESOLVED_GROUP',
      groupId: json['group_id']?.toString(),
      groupName: json['group_name']?.toString() ?? '',
      currency: json['currency']?.toString() ?? 'INR',
      existingMemberCount: (json['existing_member_count'] as num?)?.toInt() ?? 0,
      matchingGroups: (json['matching_groups'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (g) => MatchingGroupOptionModel.fromJson(
              Map<String, dynamic>.from(g),
            ),
          )
          .toList(),
      message: json['message']?.toString() ?? '',
    );
  }
}

class SplitwiseImportPreviewModel {
  final bool canImport;
  final String batchKey;
  final String sourceFileSha256;
  final SplitwiseImportTargetGroupPreviewModel targetGroup;
  final String currency;
  final DateTime? dateStart;
  final DateTime? dateEnd;
  final int totalTransactionRows;
  final int expenseRowsCount;
  final int paymentRowsCount;
  final int newRowsToImportCount;
  final int reconstructedExpenseCount;
  final int adjustmentExpenseCount;
  final int alreadyImportedCount;
  final double totalExpenseAmount;
  final double totalPaymentAmount;
  final bool summaryRowFound;
  final bool summaryRowExcluded;
  final Map<String, double> summaryRowBalances;
  final List<ImportMemberMappingModel> memberMappings;
  final List<ImportRowDiagnosticModel> invalidRows;
  final List<ImportRowDiagnosticModel> duplicateRows;
  final List<ImportRowDiagnosticModel> ambiguousTransactions;
  final List<ImportRowDiagnosticModel> roundingAdjustments;
  final List<MemberBalanceReconciliationModel> balanceReconciliation;
  final List<String> validationErrors;
  final List<String> warnings;

  const SplitwiseImportPreviewModel({
    required this.canImport,
    required this.batchKey,
    required this.sourceFileSha256,
    required this.targetGroup,
    required this.currency,
    this.dateStart,
    this.dateEnd,
    required this.totalTransactionRows,
    required this.expenseRowsCount,
    required this.paymentRowsCount,
    required this.newRowsToImportCount,
    required this.reconstructedExpenseCount,
    required this.adjustmentExpenseCount,
    required this.alreadyImportedCount,
    required this.totalExpenseAmount,
    required this.totalPaymentAmount,
    required this.summaryRowFound,
    this.summaryRowExcluded = true,
    this.summaryRowBalances = const {},
    this.memberMappings = const [],
    this.invalidRows = const [],
    this.duplicateRows = const [],
    this.ambiguousTransactions = const [],
    this.roundingAdjustments = const [],
    this.balanceReconciliation = const [],
    this.validationErrors = const [],
    this.warnings = const [],
  });

  factory SplitwiseImportPreviewModel.fromJson(Map<String, dynamic> json) {
    List<ImportRowDiagnosticModel> parseDiags(String key) =>
        (json[key] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
              (d) => ImportRowDiagnosticModel.fromJson(
                Map<String, dynamic>.from(d),
              ),
            )
            .toList();

    final rawSummary =
        json['summary_row_balances'] as Map<String, dynamic>? ?? const {};

    return SplitwiseImportPreviewModel(
      canImport: json['can_import'] == true,
      batchKey: json['batch_key']?.toString() ?? '',
      sourceFileSha256: json['source_file_sha256']?.toString() ?? '',
      targetGroup: SplitwiseImportTargetGroupPreviewModel.fromJson(
        Map<String, dynamic>.from(
          json['target_group'] as Map? ?? const {},
        ),
      ),
      currency: json['currency']?.toString() ?? 'INR',
      dateStart: json['date_start'] != null
          ? DateTime.tryParse(json['date_start'].toString())
          : null,
      dateEnd: json['date_end'] != null
          ? DateTime.tryParse(json['date_end'].toString())
          : null,
      totalTransactionRows:
          (json['total_transaction_rows'] as num?)?.toInt() ?? 0,
      expenseRowsCount: (json['expense_rows_count'] as num?)?.toInt() ?? 0,
      paymentRowsCount: (json['payment_rows_count'] as num?)?.toInt() ?? 0,
      newRowsToImportCount:
          (json['new_rows_to_import_count'] as num?)?.toInt() ?? 0,
      reconstructedExpenseCount:
          (json['reconstructed_expense_count'] as num?)?.toInt() ?? 0,
      adjustmentExpenseCount:
          (json['adjustment_expense_count'] as num?)?.toInt() ?? 0,
      alreadyImportedCount:
          (json['already_imported_count'] as num?)?.toInt() ?? 0,
      totalExpenseAmount: _parseDouble(json['total_expense_amount']),
      totalPaymentAmount: _parseDouble(json['total_payment_amount']),
      summaryRowFound: json['summary_row_found'] == true,
      summaryRowExcluded: json['summary_row_excluded'] != false,
      summaryRowBalances: rawSummary.map(
        (k, v) => MapEntry(k, _parseDouble(v)),
      ),
      memberMappings: (json['member_mappings'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (m) => ImportMemberMappingModel.fromJson(
              Map<String, dynamic>.from(m),
            ),
          )
          .toList(),
      invalidRows: parseDiags('invalid_rows'),
      duplicateRows: parseDiags('duplicate_rows'),
      ambiguousTransactions: parseDiags('ambiguous_transactions'),
      roundingAdjustments: parseDiags('rounding_adjustments'),
      balanceReconciliation:
          (json['balance_reconciliation'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (r) => MemberBalanceReconciliationModel.fromJson(
                  Map<String, dynamic>.from(r),
                ),
              )
              .toList(),
      validationErrors:
          (json['validation_errors'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(),
      warnings: (json['warnings'] as List<dynamic>? ?? const [])
          .map((w) => w.toString())
          .toList(),
    );
  }
}

class ReconciliationChecksSummaryModel {
  final bool allPassed;
  final Map<String, bool> checks;
  final List<String> details;

  const ReconciliationChecksSummaryModel({
    required this.allPassed,
    this.checks = const {},
    this.details = const [],
  });

  factory ReconciliationChecksSummaryModel.fromJson(Map<String, dynamic> json) {
    final rawChecks = json['checks'] as Map<String, dynamic>? ?? const {};
    return ReconciliationChecksSummaryModel(
      allPassed: json['all_passed'] == true,
      checks: rawChecks.map((k, v) => MapEntry(k, v == true)),
      details: (json['details'] as List<dynamic>? ?? const [])
          .map((d) => d.toString())
          .toList(),
    );
  }
}

class SplitwiseImportExecuteModel {
  final String batchId;
  final String batchKey;
  final String status;
  final bool idempotentReplay;
  final String groupId;
  final String groupName;
  final String currency;
  final bool createdNewGroup;
  final int importedExpenseCount;
  final int importedAdjustmentCount;
  final int importedSettlementCount;
  final int skippedDuplicateCount;
  final int totalExpenseRecordsRepresented;
  final int totalPaymentRecordsRepresented;
  final double totalExpenseAmount;
  final double totalPaymentAmount;
  final bool reconciliationPassed;
  final ReconciliationChecksSummaryModel reconciliationChecks;
  final List<MemberBalanceReconciliationModel> balanceReconciliation;
  final List<ImportRowDiagnosticModel> ambiguousTransactions;

  const SplitwiseImportExecuteModel({
    required this.batchId,
    required this.batchKey,
    required this.status,
    this.idempotentReplay = false,
    required this.groupId,
    required this.groupName,
    required this.currency,
    this.createdNewGroup = false,
    required this.importedExpenseCount,
    required this.importedAdjustmentCount,
    required this.importedSettlementCount,
    required this.skippedDuplicateCount,
    required this.totalExpenseRecordsRepresented,
    required this.totalPaymentRecordsRepresented,
    required this.totalExpenseAmount,
    required this.totalPaymentAmount,
    required this.reconciliationPassed,
    required this.reconciliationChecks,
    this.balanceReconciliation = const [],
    this.ambiguousTransactions = const [],
  });

  factory SplitwiseImportExecuteModel.fromJson(Map<String, dynamic> json) {
    return SplitwiseImportExecuteModel(
      batchId: json['batch_id']?.toString() ?? '',
      batchKey: json['batch_key']?.toString() ?? '',
      status: json['status']?.toString() ?? 'FAILED',
      idempotentReplay: json['idempotent_replay'] == true,
      groupId: json['group_id']?.toString() ?? '',
      groupName: json['group_name']?.toString() ?? '',
      currency: json['currency']?.toString() ?? 'INR',
      createdNewGroup: json['created_new_group'] == true,
      importedExpenseCount:
          (json['imported_expense_count'] as num?)?.toInt() ?? 0,
      importedAdjustmentCount:
          (json['imported_adjustment_count'] as num?)?.toInt() ?? 0,
      importedSettlementCount:
          (json['imported_settlement_count'] as num?)?.toInt() ?? 0,
      skippedDuplicateCount:
          (json['skipped_duplicate_count'] as num?)?.toInt() ?? 0,
      totalExpenseRecordsRepresented:
          (json['total_expense_records_represented'] as num?)?.toInt() ?? 0,
      totalPaymentRecordsRepresented:
          (json['total_payment_records_represented'] as num?)?.toInt() ?? 0,
      totalExpenseAmount: _parseDouble(json['total_expense_amount']),
      totalPaymentAmount: _parseDouble(json['total_payment_amount']),
      reconciliationPassed: json['reconciliation_passed'] == true,
      reconciliationChecks: ReconciliationChecksSummaryModel.fromJson(
        Map<String, dynamic>.from(
          json['reconciliation_checks'] as Map? ?? const {},
        ),
      ),
      balanceReconciliation:
          (json['balance_reconciliation'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (r) => MemberBalanceReconciliationModel.fromJson(
                  Map<String, dynamic>.from(r),
                ),
              )
              .toList(),
      ambiguousTransactions:
          (json['ambiguous_transactions'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (d) => ImportRowDiagnosticModel.fromJson(
                  Map<String, dynamic>.from(d),
                ),
              )
              .toList(),
    );
  }
}

class HistoricalImportBatchSummaryModel {
  final String id;
  final String groupId;
  final String createdBy;
  final String sourceProvider;
  final String batchKey;
  final String? sourceFileName;
  final String currency;
  final String status;
  final int totalRowsParsed;
  final int expenseRowsCount;
  final int paymentRowsCount;
  final int reconstructedExpenseCount;
  final int adjustmentExpenseCount;
  final double importedExpenseAmount;
  final double importedPaymentAmount;
  final DateTime? dateStart;
  final DateTime? dateEnd;
  final DateTime createdAt;
  final DateTime? completedAt;

  const HistoricalImportBatchSummaryModel({
    required this.id,
    required this.groupId,
    required this.createdBy,
    required this.sourceProvider,
    required this.batchKey,
    this.sourceFileName,
    required this.currency,
    required this.status,
    required this.totalRowsParsed,
    required this.expenseRowsCount,
    required this.paymentRowsCount,
    required this.reconstructedExpenseCount,
    required this.adjustmentExpenseCount,
    required this.importedExpenseAmount,
    required this.importedPaymentAmount,
    this.dateStart,
    this.dateEnd,
    required this.createdAt,
    this.completedAt,
  });

  factory HistoricalImportBatchSummaryModel.fromJson(
    Map<String, dynamic> json,
  ) {
    return HistoricalImportBatchSummaryModel(
      id: json['id']?.toString() ?? '',
      groupId: json['group_id']?.toString() ?? '',
      createdBy: json['created_by']?.toString() ?? '',
      sourceProvider: json['source_provider']?.toString() ?? 'SPLITWISE_CSV',
      batchKey: json['batch_key']?.toString() ?? '',
      sourceFileName: json['source_file_name']?.toString(),
      currency: json['currency']?.toString() ?? 'INR',
      status: json['status']?.toString() ?? '',
      totalRowsParsed: (json['total_rows_parsed'] as num?)?.toInt() ?? 0,
      expenseRowsCount: (json['expense_rows_count'] as num?)?.toInt() ?? 0,
      paymentRowsCount: (json['payment_rows_count'] as num?)?.toInt() ?? 0,
      reconstructedExpenseCount:
          (json['reconstructed_expense_count'] as num?)?.toInt() ?? 0,
      adjustmentExpenseCount:
          (json['adjustment_expense_count'] as num?)?.toInt() ?? 0,
      importedExpenseAmount: _parseDouble(json['imported_expense_amount']),
      importedPaymentAmount: _parseDouble(json['imported_payment_amount']),
      dateStart: json['date_start'] != null
          ? DateTime.tryParse(json['date_start'].toString())
          : null,
      dateEnd: json['date_end'] != null
          ? DateTime.tryParse(json['date_end'].toString())
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'].toString())
          : DateTime.now(),
      completedAt: json['completed_at'] != null
          ? DateTime.tryParse(json['completed_at'].toString())
          : null,
    );
  }
}
