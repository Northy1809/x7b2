import 'package:smooth_app/helpers/gs1_code.dart';
import 'package:smooth_app/services/brand_text_matcher.dart';

/// A second chance for a barcode the camera could not read from the bars
/// (20/11 2026): blur, glare, a curved pack. The digits printed under the
/// bars are often still readable as text.
///
/// 1/12: only text that looks like those digits counts. Joining any digit
/// groups on the pack (dates, phone numbers, nutrition) gave a code with a
/// right check digit one time in ten: on the 360 test photos read by Apple
/// Vision the old way chose a wrong code 46 times against 88 right ones.
/// This way: 77 right, 0 wrong.
class BarcodeRescue {
  const BarcodeRescue._();

  /// How the digits under the bars are grouped, as printed and as text
  /// readers split them: EAN-13 (1 + 6 + 6), UPC-A (1 + 5 + 5 + 1), EAN-8
  /// (4 + 4), or in one run.
  static const Set<String> _layouts = <String>{
    '13', '1 6 6', '7 6', '1 12', //
    '12', '1 5 5 1', //
    '8', '4 4',
  };

  static final RegExp _digitsOnly = RegExp(r'^[0-9 ]+$');

  /// The product code in lines of text without places (the order they
  /// were read in), or null. See [fromLines].
  static String? fromText(final List<String> lines) =>
      fromLines(<PackTextLine>[for (final String l in lines) PackTextLine(l, 1)]);

  /// The product code printed under the bars, or null.
  ///
  /// A line counts only when it is nothing but digits, grouped like the
  /// digits under a barcode, alone or with one more such line on the same
  /// row (the first digit of an EAN-13 often stands apart). Two lines go in
  /// the order they stand left to right; when that is not known and both
  /// orders make a code (always so for the halves of an EAN-8), nothing is
  /// returned. The check digit must be right, shop-only codes (weighed
  /// food) do not count, and two different codes give none.
  static String? fromLines(final List<PackTextLine> lines) {
    final List<(PackTextLine, List<String>)> numbers = <(PackTextLine, List<String>)>[
      for (final PackTextLine l in lines)
        if (_digitsOnly.hasMatch(l.text.trim()))
          (l, l.text.trim().split(' ').where((String g) => g.isNotEmpty).toList()),
    ];
    final Set<String> found = <String>{};
    for (int i = 0; i < numbers.length; i++) {
      _add(found, numbers[i].$2);
      for (int j = i + 1; j < numbers.length; j++) {
        final PackTextLine a = numbers[i].$1;
        final PackTextLine b = numbers[j].$1;
        final bool placed = a.placed && b.placed;
        if (placed) {
          final double row = (a.height > b.height ? a.height : b.height) * 0.6;
          if ((a.top + a.height / 2 - b.top - b.height / 2).abs() > row) {
            continue;
          }
          final bool aFirst = a.left <= b.left;
          _add(found, aFirst ? <String>[...numbers[i].$2, ...numbers[j].$2] : <String>[...numbers[j].$2, ...numbers[i].$2]);
          continue;
        }
        // Not placed: only lines read one after the other, and only when
        // just one order makes a code.
        if (j != i + 1) {
          continue;
        }
        final String? ab = _code(<String>[...numbers[i].$2, ...numbers[j].$2]);
        final String? ba = _code(<String>[...numbers[j].$2, ...numbers[i].$2]);
        if ((ab == null) != (ba == null)) {
          found.add((ab ?? ba)!);
        }
      }
    }
    return found.length == 1 ? found.single : null;
  }

  static void _add(final Set<String> found, final List<String> groups) {
    final String? code = _code(groups);
    if (code != null) {
      found.add(code);
    }
  }

  /// The product code [groups] make, when they are laid out like the
  /// digits under a barcode and the check digit is right.
  static String? _code(final List<String> groups) {
    if (!_layouts.contains(groups.map((String g) => g.length).join(' '))) {
      return null;
    }
    final String raw = groups.join();
    if (!Gs1Code.hasValidCheckDigit(raw)) {
      return null;
    }
    final String? product = Gs1Code.toProductCode(raw);
    if (product == null || (product.length == 13 && Gs1Code.isInStoreCode(product))) {
      return null;
    }
    return product;
  }
}
