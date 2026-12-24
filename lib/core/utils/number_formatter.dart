/// Utility class for formatting numbers across the app.
class NumberFormatter {
  const NumberFormatter._();

  /// Converts numbers >= 10,000 into standard compact suffixes (K, M, B, T):
  /// - Under 10,000: Full number with commas (e.g., 0, 450, 9,999)
  /// - 10K - 999K: "X.XK" or "XXK" (e.g., 12.5K, 100K)
  /// - 1M - 999M: "X.XM" (e.g., 1.2M)
  /// - 1B - 999B: "X.XB" (e.g., 1.2B)
  /// - 1T+: "X.XT" (e.g., 1.2T)
  static String _formatScaled(num value, num divisor, String suffix) {
    final double rounded = (value / divisor * 10).round() / 10;
    return '${rounded.toStringAsFixed(rounded % 1 == 0 ? 0 : 1)}$suffix';
  }

  static String formatCompact(num value) {
    if (value.isNaN || value.isInfinite) return '0';
    if (value < 0) {
      return '-${formatCompact(-value)}';
    }

    if (value < 10000) {
      // Show full integer with commas for values below 10k (e.g. 9,999)
      return value.toInt().toString().replaceAllMapped(
        RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
        (Match m) => '${m[1]},',
      );
    } else if (value < 999950) {
      // 10K - 999.9K (999,950+ rounds cleanly to 1M instead of 1000.0K)
      return _formatScaled(value, 1000, 'K');
    } else if (value < 999950000) {
      // 1M - 999.9M
      return _formatScaled(value, 1000000, 'M');
    } else if (value < 999950000000) {
      // 1B - 999.9B
      return _formatScaled(value, 1000000000, 'B');
    } else {
      // 1T+
      return _formatScaled(value, 1000000000000, 'T');
    }
  }

  /// Formats an integer or number with commas (e.g., 125,000).
  static String formatWithCommas(num value) {
    if (value.isNaN || value.isInfinite) return '0';
    final isNegative = value < 0;
    final intPart = value.abs().truncate().toString();
    final formatted = intPart.replaceAllMapped(
      RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
      (Match m) => '${m[1]},',
    );
    return isNegative ? '-$formatted' : formatted;
  }
}
