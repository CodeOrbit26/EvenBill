import 'package:intl/intl.dart';

/// Immutable metadata for a supported EvenBill currency.
class CurrencyMeta {
  final String code;
  final String name;
  final String symbol;
  final String flag;
  final int decimalDigits;
  final List<double> quickAddDeltas;

  const CurrencyMeta({
    required this.code,
    required this.name,
    required this.symbol,
    required this.flag,
    this.decimalDigits = 2,
    this.quickAddDeltas = const [10, 25, 50, 100, 200],
  });
}

/// Centralized currency definitions aligned with backend ISO-4217 rules.
class CurrencyConstants {
  /// Default fallback currency when no user/account preference has been set.
  static const String defaultCurrency = 'INR';

  static const List<CurrencyMeta> supportedCurrencies = [
    CurrencyMeta(
      code: 'INR',
      name: 'Indian Rupee',
      symbol: '₹',
      flag: '🇮🇳',
      decimalDigits: 2,
      quickAddDeltas: [100, 500, 1000, 2000, 5000],
    ),
    CurrencyMeta(code: 'USD', name: 'US Dollar', symbol: '\$', flag: '🇺🇸'),
    CurrencyMeta(code: 'EUR', name: 'Euro', symbol: '€', flag: '🇪🇺'),
    CurrencyMeta(code: 'GBP', name: 'British Pound', symbol: '£', flag: '🇬🇧'),
    CurrencyMeta(
      code: 'JPY',
      name: 'Japanese Yen',
      symbol: '¥',
      flag: '🇯🇵',
      decimalDigits: 0,
      quickAddDeltas: [100, 500, 1000, 2000, 5000],
    ),
    CurrencyMeta(
      code: 'CAD',
      name: 'Canadian Dollar',
      symbol: 'C\$',
      flag: '🇨🇦',
    ),
    CurrencyMeta(
      code: 'AUD',
      name: 'Australian Dollar',
      symbol: 'A\$',
      flag: '🇦🇺',
    ),
    CurrencyMeta(code: 'AED', name: 'UAE Dirham', symbol: 'AED ', flag: '🇦🇪'),
    CurrencyMeta(
      code: 'SGD',
      name: 'Singapore Dollar',
      symbol: 'S\$',
      flag: '🇸🇬',
    ),
    CurrencyMeta(
      code: 'CHF',
      name: 'Swiss Franc',
      symbol: 'CHF ',
      flag: '🇨🇭',
    ),
    CurrencyMeta(
      code: 'CNY',
      name: 'Chinese Yuan',
      symbol: 'CN¥',
      flag: '🇨🇳',
    ),
  ];

  static const Set<String> _zeroDecimalCurrencies = {
    'JPY',
    'KRW',
    'VND',
    'IDR',
    'CLP',
  };
  static const Set<String> _threeDecimalCurrencies = {
    'BHD',
    'KWD',
    'OMR',
    'JOD',
    'TND',
  };

  static String normalize(String? code, {String fallback = defaultCurrency}) {
    final cleaned = code?.trim().toUpperCase() ?? '';
    return cleaned.isNotEmpty ? cleaned : fallback;
  }

  static CurrencyMeta metaFor(String? code) {
    final normalized = normalize(code);
    for (final c in supportedCurrencies) {
      if (c.code == normalized) return c;
    }
    return CurrencyMeta(
      code: normalized,
      name: normalized,
      symbol: '$normalized ',
      flag: '🌐',
      decimalDigits: decimalsFor(normalized),
    );
  }

  static String symbolFor(String? code) {
    final normalized = normalize(code);
    for (final c in supportedCurrencies) {
      if (c.code == normalized) return c.symbol;
    }
    return '$normalized ';
  }

  static String flagFor(String? code) {
    final normalized = normalize(code);
    for (final c in supportedCurrencies) {
      if (c.code == normalized) return c.flag;
    }
    return '🌐';
  }

  static int decimalsFor(String? code) {
    final normalized = normalize(code);
    if (_zeroDecimalCurrencies.contains(normalized)) return 0;
    if (_threeDecimalCurrencies.contains(normalized)) return 3;
    return 2;
  }

  static List<double> quickAddDeltasFor(String? code) {
    final normalized = normalize(code);
    for (final c in supportedCurrencies) {
      if (c.code == normalized) return c.quickAddDeltas;
    }
    return const [10, 25, 50, 100, 200];
  }

  static String formatAmount(
    double amount,
    String? currency, {
    bool showSign = false,
  }) {
    final normalized = normalize(currency);
    final digits = decimalsFor(normalized);
    final formatter = NumberFormat.currency(
      symbol: symbolFor(normalized),
      decimalDigits: digits,
    );
    final formatted = formatter.format(amount.abs());
    if (showSign) {
      if (amount > 0) return '+$formatted';
      if (amount < 0) return '-$formatted';
    }
    return amount < 0 ? '-$formatted' : formatted;
  }

  // Matches backend FXService ECB daily reference benchmarks (1 EUR in currency)
  static const Map<String, double> _ecbEurBenchmarks = {
    'EUR': 1.0,
    'USD': 1.085,
    'GBP': 0.854,
    'JPY': 163.2,
    'CAD': 1.472,
    'AUD': 1.645,
    'CHF': 0.968,
    'INR': 90.45,
    'SGD': 1.458,
    'CNY': 7.865,
    'AED': 3.984663,
  };

  /// Estimates the INR equivalent for UX preview using backend ECB benchmark ratios.
  static double estimateInr(double amount, String? currency) {
    final norm = normalize(currency, fallback: 'INR');
    if (norm == 'INR') return amount;
    final fromEur = _ecbEurBenchmarks[norm];
    final inrEur = _ecbEurBenchmarks['INR']!;
    if (fromEur == null || fromEur <= 0) return amount;
    return (amount * (inrEur / fromEur));
  }

  /// Formats INR allowance cleanly (e.g. ₹1,500 or ₹1,100.50).
  static String formatInr(double amount) {
    final rounded = (amount * 100).round() / 100.0;
    final isWhole = (rounded - rounded.roundToDouble()).abs() < 0.005;
    final formatter = NumberFormat.currency(
      locale: 'en_IN',
      symbol: '₹',
      decimalDigits: isWhole ? 0 : 2,
    );
    return formatter.format(rounded.abs());
  }
}
