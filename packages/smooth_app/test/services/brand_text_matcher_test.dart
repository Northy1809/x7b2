import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smooth_app/services/brand_text_matcher.dart';
import 'package:smooth_app/services/label_ocr.dart';
import 'package:smooth_app/services/ownership_local_db.dart';
import 'package:smooth_app/services/ownership_service.dart';
import 'package:smooth_app/services/photo_analyzer.dart';

OwnershipLocalDb _db() => OwnershipLocalDb.fromJson(<String, dynamic>{
  'strings': <String>['Ferrero SpA', 'Nutella', 'Nestlé', 'Nesquik', 'ARGE Heumilch', 'Lurpak', 'Arla Foods', 'Kinder'],
  'brands': <String, dynamic>{
    'nutella': <dynamic>[0, 'w', <int>[1, 0], ''],
    'kinder': <dynamic>[0, 'w', <int>[7, 0], ''],
    'nesquik': <dynamic>[2, 'w', <int>[3, 2], ''],
    // A real DB oddity: "lait" (milk) is a brand of some small company.
    'lait': <dynamic>[4, 'w', <int>[4], ''],
    'lurpak': <dynamic>[6, 'w', <int>[5, 6], ''],
  },
  'by_country': <String, dynamic>{},
  'prefix': <String, dynamic>{},
  'emb': <String, dynamic>{},
  'companies': <String, dynamic>{'arla foods': 6, 'arla foods amba': 6},
});

class _FakeOcr implements LabelOcr {
  const _FakeOcr(this.lines);

  final List<PackTextLine> lines;

  @override
  Future<LabelText> readLines(String imagePath) async =>
      LabelText(lines.map((PackTextLine l) => l.text).join('\n'), lines);

  @override
  Future<String> readText(String imagePath) async => (await readLines(imagePath)).text;
}

void main() {
  group('BrandTextMatcher', () {
    test('finds the brand in the biggest text', () {
      final List<BrandCandidate> c = BrandTextMatcher(_db(), const <String>{}).match(const <PackTextLine>[
        PackTextLine('pâte à tartiner aux noisettes', 20.0),
        PackTextLine('NUTELLA', 110.0),
        PackTextLine('Nesquik inside', 12.0),
      ]);
      expect(c.first.name, 'Nutella');
      expect(c.first.owner.owner, 'Ferrero SpA');
      // 1/12: one word inside a line of other words is no brand.
      expect(c.map((BrandCandidate b) => b.owner.owner), isNot(contains('Nestlé')));
    });

    test('1/12: a one-word line counts, the same word in running text does not', () {
      final BrandTextMatcher m = BrandTextMatcher(_db(), const <String>{});
      expect(m.match(const <PackTextLine>[PackTextLine('Nesquik', 12.0), PackTextLine('cacao', 90.0)]).single.owner.owner, 'Nestlé');
      expect(m.match(const <PackTextLine>[PackTextLine('sans nesquik ni sucre ajouté', 12.0)]), isEmpty);
    });

    test('1/12: a brand set on two lines is read as one', () {
      final OwnershipLocalDb db = OwnershipLocalDb.fromJson(<String, dynamic>{
        'strings': <String>['Alfred Ritter', 'Savencia', 'Nestlé'],
        'brands': <String, dynamic>{
          'ritter sport': <dynamic>[0, 'w', <int>[0], ''],
          'coeur de lion': <dynamic>[1, 'w', <int>[1], ''],
          'lion': <dynamic>[2, 'w', <int>[2], ''],
        },
        'by_country': <String, dynamic>{},
        'prefix': <String, dynamic>{},
        'emb': <String, dynamic>{},
        'companies': <String, dynamic>{},
      });
      final BrandTextMatcher m = BrandTextMatcher(db, const <String>{});
      // "Ritter" above "SPORT", letters the same size.
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('Ritter', 120, left: 100, top: 100),
          PackTextLine('HAZELNUTS', 60, left: 100, top: 600),
          PackTextLine('SPORT', 110, left: 120, top: 220),
        ]).first.owner.owner,
        'Alfred Ritter',
      );
      // "CŒUR" over "LION" (the "de" not read): not Nestlé's Lion.
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('CAMEMBERT', 235, left: 546, top: 75),
          PackTextLine('COUR', 357, left: 421, top: 747),
          PackTextLine('LION', 350, left: 541, top: 1133),
        ]),
        isEmpty,
      );
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('CŒUR DE', 357, left: 421, top: 747),
          PackTextLine('LION', 350, left: 541, top: 1133),
        ]).first.owner.owner,
        'Savencia',
      );
    });

    test('5/12: a one-word brand inside a longer brand of another owner on the pack is dropped', () {
      final OwnershipLocalDb db = OwnershipLocalDb.fromJson(<String, dynamic>{
        'strings': <String>['Savencia', 'Nestlé', 'McIlhenny Company'],
        'brands': <String, dynamic>{
          'coeur de lion': <dynamic>[0, 'w', <int>[0], ''],
          'lion': <dynamic>[1, 'w', <int>[1], ''],
          'lion bar': <dynamic>[1, 'w', <int>[1], ''],
          'sauce': <dynamic>[2, 'w', <int>[2], ''],
        },
        'by_country': <String, dynamic>{},
        'prefix': <String, dynamic>{},
        'emb': <String, dynamic>{},
        'companies': <String, dynamic>{},
      });
      final BrandTextMatcher m = BrandTextMatcher(db, const <String>{'sauce'});
      // The phone's reader put "CŒUR DE" far from "LION": still not Nestlé.
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('CŒUR DE', 120, left: 40, top: 100),
          PackTextLine('Camembert', 60, left: 40, top: 500),
          PackTextLine('LION', 350, left: 541, top: 1400),
        ]).map((BrandCandidate c) => c.owner.owner),
        isNot(contains('Nestlé')),
      );
      // The Œ lost by the reader ("CEUR"): still not Nestlé.
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('CEUR', 300, left: 40, top: 100),
          PackTextLine('LION', 350, left: 541, top: 1400),
        ]).map((BrandCandidate c) => c.owner.owner),
        isNot(contains('Nestlé')),
      );
      // 6/12: what the phone's reader really gave (no "CŒUR" at all).
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('CAMEMB ABERT', 455, left: 501, top: -1),
          PackTextLine('177', 147, left: 1660, top: 587),
          PackTextLine('F', 236, left: 979, top: 803),
          PackTextLine('D', 71, left: 1457, top: 862),
          PackTextLine('DE', 63, left: 964, top: 1104),
          PackTextLine('LION', 517, left: 447, top: 1077),
          PackTextLine('FROMAGERIE', 44, left: 1537, top: 1239),
          PackTextLine('DE DUCEY', 40, left: 1569, top: 1296),
        ]).map((BrandCandidate c) => c.owner.owner),
        isNot(contains('Nestlé')),
      );
      // The same owner's longer brand ("Lion Bar") keeps "Lion".
      expect(
        m.match(const <PackTextLine>[
          PackTextLine('LION', 300),
          PackTextLine('chocolate bar with caramel', 40),
        ]).single.owner.owner,
        'Nestlé',
      );
      // "Sauce" is a pack word (the DB had it as Tabasco's).
      expect(m.match(const <PackTextLine>[PackTextLine('Sauce', 200)]), isEmpty);
    });

    test('skips pack words, even when the DB has them as a brand', () {
      final BrandTextMatcher m = BrandTextMatcher(_db(), const <String>{'lait'});
      expect(m.match(const <PackTextLine>[PackTextLine('LAIT', 100.0)]), isEmpty);
      // Without the list, "lait" would have been taken for a brand.
      expect(BrandTextMatcher(_db(), const <String>{}).match(const <PackTextLine>[PackTextLine('LAIT', 100.0)]), isNotEmpty);
    });

    test('one candidate per owner', () {
      final List<BrandCandidate> c = BrandTextMatcher(_db(), const <String>{}).match(const <PackTextLine>[
        PackTextLine('Kinder', 80.0),
        PackTextLine('Nutella', 40.0),
      ]);
      expect(c, hasLength(1));
      expect(c.single.name, 'Kinder');
    });

    test('nothing to read', () {
      expect(BrandTextMatcher(_db(), const <String>{}).match(const <PackTextLine>[]), isEmpty);
      expect(
        BrandTextMatcher(_db(), const <String>{}).match(const <PackTextLine>[PackTextLine('400 g', 50.0)]),
        isEmpty,
      );
    });

    test('the bundled pack-word list loads and blocks known traps', () {
      final Set<String> words = BrandTextMatcher.parsePackWords(
        File(BrandTextMatcher.packWordsAsset).readAsStringSync(),
      );
      expect(words, containsAll(<String>['lait', 'pesto', 'nutri', 'chips']));
      expect(words, isNot(contains('nutella')));
      expect(words.any((String w) => w.startsWith('#')), isFalse);
    });
  });

  group('PhotoAnalyzer', () {
    PhotoAnalyzer analyzer(final List<PackTextLine> lines, {String? barcode, BrandOwnerResult? online}) => PhotoAnalyzer(
      ocr: _FakeOcr(lines),
      readBarcode: (_) async => barcode,
      localDb: () async => _db(),
      packWords: () async => const <String>{},
      online: (_) async => online,
      enhancedRead: (_, _) async => null,
    );

    test('a barcode in the photo is read, and the brand too (for an unknown barcode)', () async {
      final PhotoAnalysis a = await analyzer(const <PackTextLine>[PackTextLine('Nutella', 9.0)], barcode: '3017620422003')
          .analyze('x.jpg');
      expect(a.barcode, '3017620422003');
      expect(a.brands.single.owner.owner, 'Ferrero SpA');
    });

    test('a barcode with no brand on the photo: nothing guessed online', () async {
      final PhotoAnalysis a = await analyzer(
        const <PackTextLine>[PackTextLine('Gillette', 90.0)],
        barcode: '3017620422003',
        online: BrandOwnerResult(
          ownerCompany: 'Procter & Gamble',
          ownerChain: const <String>['Gillette', 'Procter & Gamble'],
          source: BrandOwnerSource.wikidata,
        ),
      ).analyze('x.jpg');
      expect(a.barcode, '3017620422003');
      expect(a.brands, isEmpty);
    });

    test('brand on the front, then the company named on the label', () async {
      final List<int> steps = <int>[];
      final PhotoAnalysis a = await analyzer(const <PackTextLine>[
        PackTextLine('Nesquik', 90.0),
        PackTextLine('Fremstillet for: Arla Foods amba', 10.0),
        PackTextLine('Sønderhøj 14, 8260 Viby J', 10.0),
      ]).analyze('x.jpg', onStep: steps.add);
      expect(a.brands.first.owner.owner, 'Nestlé');
      expect(a.brands.map((BrandCandidate b) => b.owner.owner), contains('Arla Foods'));
      expect(steps, <int>[0, 1, 2, 3]);
    });

    test('nothing offline: asks Wikidata about the biggest words', () async {
      final PhotoAnalysis a = await analyzer(
        const <PackTextLine>[PackTextLine('Gillette', 90.0)],
        online: BrandOwnerResult(
          ownerCompany: 'Procter & Gamble',
          ownerChain: const <String>['Gillette', 'Procter & Gamble'],
          source: BrandOwnerSource.wikidata,
        ),
      ).analyze('x.jpg');
      expect(a.brands.single.owner.owner, 'Procter & Gamble');
      expect(a.brands.single.name, 'Gillette');
    });

    test('a failing reader never throws', () async {
      final PhotoAnalysis a = await PhotoAnalyzer(
        ocr: const _FakeOcr(<PackTextLine>[]),
        readBarcode: (_) async => throw Exception('no camera'),
        localDb: () async => throw Exception('no db'),
        packWords: () async => const <String>{},
        online: (_) async => null,
      ).analyze('x.jpg');
      expect(a.isEmpty, isTrue);
    });
  });
}
