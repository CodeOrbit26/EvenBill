import '../constants/currency_constants.dart';

class Money {
  final double amount;
  final String currency;

  const Money({
    required this.amount,
    required this.currency,
  });

  String format({bool includeSign = false}) {
    return CurrencyConstants.formatAmount(
      amount,
      currency,
      showSign: includeSign,
    );
  }

  @override
  String toString() =>
      '${CurrencyConstants.normalize(currency)} ${amount.toStringAsFixed(CurrencyConstants.decimalsFor(currency))}';
}
