import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smooth_app/pages/search/search_hit_tile.dart';
import 'package:smooth_app/services/ethics_db.dart';
import 'package:smooth_app/services/ownership_local_db.dart';
import 'package:smooth_app/services/product_search_service.dart';

// 31/12: search.openfoodfacts.org sends brands as tags ("xx:nestle"). Shown
// raw, and the owner lookup missed them, so Maggi hits had no owner. These
// are real hits from the live API, run through the bundled databases.
void main() {
  late OwnershipLocalDb db;
  late EthicsDb ethics;

  setUpAll(() {
    db = OwnershipLocalDb.fromJson(
      jsonDecode(utf8.decode(gzip.decode(File(OwnershipLocalDb.assetPath).readAsBytesSync())))
          as Map<String, dynamic>,
    );
    ethics = EthicsDb.fromJson(
      jsonDecode(File('assets/ethics/ethics_db.json').readAsStringSync()) as Map<String, dynamic>,
    );
  });

  OwnerInfo? owner(final String code, final List<String> brands) => SearchHitTile.ownerInfo(
    SearchHit.fromJson(<String, dynamic>{'code': code, 'product_name': 'Maggi', 'brands': brands}),
    db,
    ethics,
  );

  test('a tagged brand finds its owner', () {
    expect(owner('0008146801666', <String>['xx:nestle'])?.displayName, 'Nestlé');
    expect(owner('6221007025122', <String>['xx:maggi'])?.displayName, 'Nestlé');
  });

  test('a tagged multi-word slug finds its owner', () {
    final OwnerInfo? o = owner('0076840100477', <String>['xx:ben-jerry-s']);
    expect(o, isNotNull);
    expect(o!.displayName, isNot(contains('xx')));
  });
}
