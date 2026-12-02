/// Validated UPI payment QR payload parser and builder.
///
/// Supports standard NPCI `upi://pay?...` URIs and rejects arbitrary URLs,
/// unsupported currencies, malformed amounts, and invalid VPAs safely without
/// logging raw QR payloads.
class UpiPaymentPayload {
  final String payeeVpa;
  final String payeeName;
  final double? amount;
  final double? minimumAmount;
  final String currency;
  final String? transactionNote;
  final String? transactionRef;
  final String? merchantCode;

  const UpiPaymentPayload({
    required this.payeeVpa,
    required this.payeeName,
    this.amount,
    this.minimumAmount,
    this.currency = 'INR',
    this.transactionNote,
    this.transactionRef,
    this.merchantCode,
  });

  /// Whether the scanned QR specified a fixed transaction amount (`am`).
  bool get hasFixedAmount => amount != null;

  /// Whether the user may edit the amount on the confirmation screen.
  bool get canEditAmount => !hasFixedAmount;

  /// Builds the external `upi://pay` URI preserving parsed merchant metadata.
  Uri buildPaymentUri({required double confirmedAmount, String? customNote}) {
    final effectiveAmount = hasFixedAmount ? amount! : confirmedAmount;
    final cleanNote = (customNote ?? transactionNote)?.trim();
    final params = <String, String>{
      'pa': payeeVpa,
      'pn': payeeName,
      'am': effectiveAmount.toStringAsFixed(2),
      'cu': currency,
      if (cleanNote != null && cleanNote.isNotEmpty) 'tn': cleanNote,
      if (transactionRef != null && transactionRef!.isNotEmpty)
        'tr': transactionRef!,
      if (merchantCode != null && merchantCode!.isNotEmpty) 'mc': merchantCode!,
    };

    return Uri(scheme: 'upi', host: 'pay', queryParameters: params);
  }
}

sealed class UpiQrParseResult {
  const UpiQrParseResult();
}

class UpiQrParseSuccess extends UpiQrParseResult {
  final UpiPaymentPayload payload;

  const UpiQrParseSuccess(this.payload);
}

class UpiQrParseFailure extends UpiQrParseResult {
  final String message;

  const UpiQrParseFailure([this.message = UpiQrParser.unsupportedQrMessage]);
}

class UpiQrParser {
  static const String unsupportedQrMessage =
      'This QR code is not a supported UPI payment QR.';

  static const Set<String> _supportedCurrencies = {'INR'};

  static final RegExp _vpaRegex = RegExp(
    r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,254}[a-zA-Z0-9]?@[a-zA-Z0-9][a-zA-Z0-9.-]{1,62}[a-zA-Z0-9]$',
  );

  static final RegExp _amountRegex = RegExp(r'^\d+(\.\d{1,2})?$');

  static bool isValidVpa(String rawVpa) {
    final vpa = rawVpa.trim();
    if (vpa.isEmpty || vpa.length > 320) return false;
    if (vpa.contains('..') || '@'.allMatches(vpa).length != 1) {
      return false;
    }
    return _vpaRegex.hasMatch(vpa);
  }

  static bool isSupportedCurrency(String? rawCurrency) {
    if (rawCurrency == null || rawCurrency.trim().isEmpty) {
      return true;
    }
    final clean = rawCurrency.trim().toUpperCase();
    return _supportedCurrencies.contains(clean);
  }

  static double? _parsePositiveAmount(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    if (!_amountRegex.hasMatch(clean)) return double.nan;
    final parsed = double.tryParse(clean);
    if (parsed == null || parsed.isNaN || parsed.isInfinite || parsed <= 0) {
      return double.nan;
    }
    return parsed;
  }

  static String? _cleanOptionalField(String? value, {int maxLength = 140}) {
    if (value == null) return null;
    final clean = value.replaceAll(RegExp(r'[\r\n\x00-\x1F]+'), ' ').trim();
    if (clean.isEmpty) return null;
    return clean.length > maxLength ? clean.substring(0, maxLength) : clean;
  }

  /// Parses and strictly validates [rawPayload].
  ///
  /// Never throws even for corrupted or hostile payloads.
  static UpiQrParseResult parse(String? rawPayload) {
    if (rawPayload == null) {
      return const UpiQrParseFailure();
    }
    final trimmed = rawPayload.trim();
    if (trimmed.isEmpty || trimmed.length > 2048) {
      return const UpiQrParseFailure();
    }

    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'upi' ||
        uri.host.toLowerCase() != 'pay' ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      return const UpiQrParseFailure();
    }

    // Normalize parameter keys case-insensitively (`PA` vs `pa`).
    final normalizedParams = <String, String>{};
    for (final entry in uri.queryParameters.entries) {
      normalizedParams[entry.key.toLowerCase().trim()] = entry.value;
    }

    final rawVpa = (normalizedParams['pa'] ?? '').trim();
    if (!isValidVpa(rawVpa)) {
      return const UpiQrParseFailure();
    }

    final rawCurrency = normalizedParams['cu'];
    if (!isSupportedCurrency(rawCurrency)) {
      return const UpiQrParseFailure();
    }
    final currency = (rawCurrency == null || rawCurrency.trim().isEmpty)
        ? 'INR'
        : rawCurrency.trim().toUpperCase();

    final parsedAmount = _parsePositiveAmount(normalizedParams['am']);
    if (parsedAmount != null && parsedAmount.isNaN) {
      return const UpiQrParseFailure();
    }

    final parsedMinAmount = _parsePositiveAmount(normalizedParams['mam']);
    if (parsedMinAmount != null && parsedMinAmount.isNaN) {
      return const UpiQrParseFailure();
    }

    if (parsedAmount != null &&
        parsedMinAmount != null &&
        parsedAmount + 1e-9 < parsedMinAmount) {
      return const UpiQrParseFailure();
    }

    final fallbackName = rawVpa.split('@').first;
    final cleanName =
        _cleanOptionalField(normalizedParams['pn'], maxLength: 100) ??
        fallbackName;

    return UpiQrParseSuccess(
      UpiPaymentPayload(
        payeeVpa: rawVpa,
        payeeName: cleanName,
        amount: parsedAmount,
        minimumAmount: parsedMinAmount,
        currency: currency,
        transactionNote: _cleanOptionalField(
          normalizedParams['tn'],
          maxLength: 120,
        ),
        transactionRef: _cleanOptionalField(
          normalizedParams['tr'],
          maxLength: 80,
        ),
        merchantCode: _cleanOptionalField(
          normalizedParams['mc'],
          maxLength: 16,
        ),
      ),
    );
  }
}
