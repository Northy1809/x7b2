import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:smooth_app/helpers/gs1_code.dart';
import 'package:smooth_app/services/ethics_db.dart';
import 'package:smooth_app/services/ownership_local_db.dart';
import 'package:smooth_app/widgets/cal_ui.dart';

/// What the barcode alone says when no database knows the product: the
/// company that registered the barcode prefix (from the offline ownership
/// database), the country of registration, or that it is a shop's own code.
class BarcodeOwnerHint extends StatefulWidget {
  const BarcodeOwnerHint({required this.barcode, this.onDark = false, super.key});

  final String barcode;

  /// White text, for the dark hero blocks.
  final bool onDark;

  @override
  State<BarcodeOwnerHint> createState() => _BarcodeOwnerHintState();
}

class _BarcodeOwnerHintState extends State<BarcodeOwnerHint> {
  String? _owner;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    String? owner;
    try {
      final OwnershipLocalDb db = await OwnershipLocalDb.load();
      final LocalOwnerResult? hit = db.lookup(barcode: widget.barcode);
      if (hit != null) {
        final EthicsDb ethics = await EthicsDb.load();
        owner = EthicsDb.displayName(hit.owner, ethics.forOwner(hit.owner, chain: hit.ethicsChain));
      }
    } catch (_) {
      // No offline data: fall back to the country line.
    }
    if (mounted) {
      setState(() {
        _owner = owner;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color text = widget.onDark ? Colors.white : theme.colorScheme.onSurface;
    final Color muted = widget.onDark
        ? Colors.white.withValues(alpha: 0.75)
        : theme.colorScheme.onSurfaceVariant;
    if (!_loaded) {
      return const SizedBox(height: 24.0);
    }
    final String code = widget.barcode;
    // 28/12: a Cal row (icon tile, small grey label, the answer in bold)
    // instead of a coloured dot and a sentence.
    final IconData icon;
    final String label;
    final String value;
    final bool long;
    if (_owner != null) {
      icon = CupertinoIcons.building_2_fill;
      label = 'Barcode registered to, likely the owner';
      value = _owner!;
      long = false;
    } else if (Gs1Code.isInStoreCode(code)) {
      icon = CupertinoIcons.tag_fill;
      label = "A shop's own barcode";
      value = 'It does not name the product, for example weighed fresh food. Look for the brand on the label.';
      long = true;
    } else {
      final String? country = Gs1Code.registrationCountry(code);
      if (country == null) {
        return const SizedBox.shrink();
      }
      icon = CupertinoIcons.globe;
      label = 'Barcode registered in';
      value = country;
      long = false;
    }
    final Color tile = widget.onDark ? Colors.white.withValues(alpha: 0.14) : calFill(context);
    return Semantics(
      container: true,
      label: '$label: $value',
      excludeSemantics: true,
      child: Row(
        crossAxisAlignment: long ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: <Widget>[
          Container(
            width: 44.0,
            height: 44.0,
            decoration: BoxDecoration(color: tile, borderRadius: BorderRadius.circular(12.0)),
            child: Icon(icon, size: 21.0, color: text),
          ),
          const SizedBox(width: 14.0),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: theme.textTheme.bodySmall?.copyWith(fontSize: 13.0, color: muted)),
                const SizedBox(height: 2.0),
                Text(
                  value,
                  style: long
                      ? theme.textTheme.bodyMedium?.copyWith(fontSize: 14.5, height: 1.35, color: text)
                      : theme.textTheme.titleMedium?.copyWith(
                          fontSize: 18.0,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                          color: text,
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
