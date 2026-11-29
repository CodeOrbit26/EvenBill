import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

typedef ExportShareHandler = Future<void> Function({
  required String filename,
  required String content,
  required String mimeType,
  required String subject,
});

/// Handles preparing, serializing (JSON / CSV), and sharing GDPR/CCPA ledger exports.
class DataExportService {
  static ExportShareHandler? _testShareHandler;

  @visibleForTesting
  static void setShareHandlerForTesting(ExportShareHandler? handler) {
    _testShareHandler = handler;
  }

  static String formatPrettyJson(Map<String, dynamic> payload) {
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  static String _csvCell(dynamic value) {
    if (value == null) return '';
    var text = value.toString();
    if (text.isNotEmpty &&
        (text.startsWith('=') ||
            text.startsWith('+') ||
            text.startsWith('@') ||
            text.startsWith('\t') ||
            text.startsWith('\r') ||
            (text.startsWith('-') && double.tryParse(text) == null))) {
      text = "'$text";
    }
    if (text.contains(',') ||
        text.contains('"') ||
        text.contains('\n') ||
        text.contains('\r')) {
      return '"${text.replaceAll('"', '""')}"';
    }
    return text;
  }

  /// Client-side CSV formatter mirroring `PrivacyService.export_to_csv` so exported
  /// data already loaded in memory can be exported offline as CSV as well.
  static String buildCsvFromExport(Map<String, dynamic> payload) {
    final lines = <String>[
      [
        'record_type',
        'id',
        'date',
        'title_or_method',
        'category_or_status',
        'group_id',
        'amount',
        'currency',
        'your_paid_or_role',
        'your_owed_or_direction',
        'details',
      ].join(','),
    ];

    void addRow(List<dynamic> cols) {
      lines.add(cols.map(_csvCell).join(','));
    }

    for (final g in (payload['groups'] as List? ?? const [])) {
      if (g is! Map) continue;
      addRow([
        'GROUP',
        g['group_id'],
        g['joined_at'],
        g['group_name'],
        g['group_type'],
        g['group_id'],
        '',
        g['base_currency'],
        g['role'],
        '',
        '',
      ]);
    }

    for (final e in (payload['expenses'] as List? ?? const [])) {
      if (e is! Map) continue;
      addRow([
        'EXPENSE',
        e['id'],
        e['date'],
        e['description'],
        e['category'],
        e['group_id'],
        e['total_amount'],
        e['currency'],
        e['your_paid_amount'] ?? '',
        e['your_owed_amount'] ?? '',
        e['notes'],
      ]);
    }

    for (final s in (payload['settlements'] as List? ?? const [])) {
      if (s is! Map) continue;
      addRow([
        'SETTLEMENT',
        s['id'],
        s['settled_at'] ?? s['created_at'],
        s['payment_method'],
        s['transaction_reference'],
        s['group_id'],
        s['amount'],
        s['currency'],
        s['payer_id'],
        s['direction'] ?? '',
        s['notes'],
      ]);
    }

    for (final r in (payload['receipts'] as List? ?? const [])) {
      if (r is! Map) continue;
      addRow([
        'RECEIPT',
        r['id'],
        r['uploaded_at'],
        r['file_name'],
        r['ocr_status'],
        r['expense_id'],
        r['extracted_total'],
        r['extracted_currency'] ?? '',
        r['extracted_merchant'],
        '',
        r['mime_type'],
      ]);
    }

    return '${lines.join('\n')}\n';
  }

  static Future<void> saveAndShareFile({
    required String filename,
    required String content,
    required String mimeType,
    String subject = 'EvenBill Personal Data Export',
  }) async {
    if (_testShareHandler != null) {
      await _testShareHandler!(
        filename: filename,
        content: content,
        mimeType: mimeType,
        subject: subject,
      );
      return;
    }

    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$filename');
    await file.writeAsString(content, flush: true);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: mimeType, name: filename)],
        subject: subject,
      ),
    );
  }
}
