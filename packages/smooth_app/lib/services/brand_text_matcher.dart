import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:smooth_app/services/ownership_local_db.dart';
import 'package:smooth_app/services/ownership_norm.dart';

/// A line of text read off a photo, with its height (any unit: only the
/// ratio to the biggest line counts — the brand is usually the biggest).
class PackTextLine {
  const PackTextLine(this.text, this.height, {this.left = -1, this.top = -1});

  final String text;
  final double height;

  /// Where the line starts on the photo (same unit as [height]); -1 when
  /// not known. 1/12: the two halves of an EAN-8 read as two lines can only
  /// be put in order by where they are: swapped, the check digit still fits.
  final double left;
  final double top;

  bool get placed => left >= 0 && top >= 0;
}

/// A brand found on the pack, with the owner the offline DB gives it.
class BrandCandidate {
  const BrandCandidate({
    required this.key,
    required this.name,
    required this.owner,
    required this.score,
  });

  /// [OwnershipNorm.normCore] of the brand.
  final String key;

  /// For display ("Nutella").
  final String name;
  final LocalOwnerResult owner;
  final double score;
}

/// Finds known brands in the text of a photographed pack: every run of 1-4
/// words of every line is looked up in the offline brand table (18 000+
/// brands); words that are just pack words ("lait", "pesto", "Nutri") are
/// skipped. Bigger text and a run that fills its line rank first.
///
/// Measured on Open Food Facts' OCR of the front photo of popular EU packs
/// (research/ocr/front_eval/match_eval.py is the Python twin; keep in step).
class BrandTextMatcher {
  BrandTextMatcher(this.db, this.packWords);

  final OwnershipLocalDb db;

  /// assets/ownership/pack_words.txt.
  final Set<String> packWords;

  static const String packWordsAsset = 'assets/ownership/pack_words.txt';
  static const int _maxWords = 4;

  static Future<Set<String>>? _packWords;

  static Future<Set<String>> loadPackWords() => _packWords ??= rootBundle
      .loadString(packWordsAsset)
      .then(parsePackWords);

  static Set<String> parsePackWords(final String text) => <String>{
    for (final String l in text.split('\n'))
      if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
  };

  /// Best first; one entry per brand and per owner.
  List<BrandCandidate> match(
    final List<PackTextLine> lines, {
    final List<String> countryTags = const <String>[],
    final int limit = 5,
  }) {
    if (lines.isEmpty) {
      return const <BrandCandidate>[];
    }
    final double hmax = lines.map((PackTextLine l) => l.height).fold(0.0, math.max);
    final Map<String, (double, String)> best = <String, (double, String)>{};
    void scan(final List<String> tokens, final double height, {final int split = 0, final bool partnered = false}) {
      final int lineLength = tokens.join(' ').length;
      final double rel = hmax <= 0 ? 1.0 : height / hmax;
      for (int n = math.min(_maxWords, tokens.length); n >= 1; n--) {
        for (int i = 0; i + n <= tokens.length; i++) {
          // Two lines read as one: only the runs that cross from one to the other.
          if (split > 0 && (i >= split || i + n <= split)) {
            continue;
          }
          final String gram = tokens.sublist(i, i + n).join(' ');
          final String key = OwnershipNorm.normCore(gram);
          if (OwnershipNorm.stopBrands.contains(key) ||
              packWords.contains(key) ||
              key.replaceAll(' ', '').length < 3 ||
              int.tryParse(key.replaceAll(' ', '')) != null ||
              !db.hasBrandKey(key)) {
            continue;
          }
          final double cover = gram.length / math.max(1, lineLength);
          // 1/12: one word inside running text ("No soy", "Saveur ... de
          // Poulet", "mantequilla" in the ingredients, "Solo i pomodori")
          // was taken for a brand on the 360 test photos. One word counts
          // only as (most of) a line of its own, as a logo is; its size
          // does not tell (Arla, Milbona, Storck are often small).
          if (n == 1 && split == 0 && cover < 0.6) {
            continue;
          }
          // 1/12: one word of a logo set on two lines ("CŒUR" over "LION")
          // is not the brand: "Lion" is Nestlé's, "Cœur de Lion" Savencia's.
          // The two lines together are looked up below.
          if (n == 1 && partnered && key.length <= 5) {
            continue;
          }
          final double score = rel * 2.0 + cover + math.min(n, 3) * 0.25 + math.min(key.length, 12) / 24.0;
          final (double, String)? old = best[key];
          if (old == null || score > old.$1) {
            best[key] = (score, gram);
          }
        }
      }
    }

    List<String> words(final PackTextLine l) =>
        OwnershipNorm.norm(l.text).split(' ').where((String t) => t.isNotEmpty).toList();
    // A one-word line with another one-word line as big right next to it
    // (not a pack word or a number): part of a logo on two lines. Only short
    // words are dropped for it: long ones ("Baxters" over "Cream of
    // Tomato", "Freshona") were right.
    bool wordy(final List<String> w) => w.any((String t) => t.length >= 3 && int.tryParse(t) == null) &&
        !packWords.contains(OwnershipNorm.normCore(w.join(' ')));
    bool partnered(final int i) {
      for (int j = 0; j < lines.length; j++) {
        if (j == i) {
          continue;
        }
        final PackTextLine a = lines[i];
        final PackTextLine b = lines[j];
        if (math.min(a.height, b.height) < math.max(a.height, b.height) * 0.8) {
          continue;
        }
        final List<String> w = words(b);
        final bool before = _nextTo(b, a, j, i);
        final bool after = _nextTo(a, b, i, j);
        if (w.length == 1 && (after || before) && wordy(w)) {
          return true;
        }
        // 5/12: on the phone the text reader gave "CŒUR DE" over "LION"
        // (two words on the line above), so "Lion" stood alone: Nestlé.
        // A line that, read with this one, is a brand of its own is a partner too.
        if (w.length <= 3) {
          final List<String> mine = words(a);
          if ((before && db.hasBrandKey(OwnershipNorm.normCore(<String>[...w, ...mine].join(' ')))) ||
              (after && db.hasBrandKey(OwnershipNorm.normCore(<String>[...mine, ...w].join(' '))))) {
            return true;
          }
        }
      }
      return false;
    }

    for (int i = 0; i < lines.length; i++) {
      final List<String> tokens = words(lines[i]);
      if (tokens.isNotEmpty) {
        scan(tokens, lines[i].height, partnered: tokens.length == 1 && partnered(i));
      }
    }
    // 1/12: a brand set on two lines ("Ritter" over "SPORT", "tic" "tac"):
    // each line next to the other, with letters of about the same size.
    for (int i = 0; i < lines.length; i++) {
      for (int j = 0; j < lines.length; j++) {
        if (i == j || !_nextTo(lines[i], lines[j], i, j)) {
          continue;
        }
        final List<String> a = words(lines[i]);
        final List<String> b = words(lines[j]);
        if (a.isEmpty || b.isEmpty || a.length + b.length > 6) {
          continue;
        }
        scan(<String>[...a, ...b], math.min(lines[i].height, lines[j].height), split: a.length);
      }
    }
    // 5/12: a one-word brand that is part of a longer brand whose other
    // words are on the pack too, with another owner, is not the brand:
    // "LION" on a Cœur de Lion camembert (Savencia) is not Nestlé's Lion,
    // wherever the reader put "CŒUR" and "DE". Same owner ("Lion Bar") stays.
    final Set<String> onPack = <String>{for (final PackTextLine l in lines) ...words(l)};
    String? ownerOf(final String key) => db.lookup(barcode: '', brands: key, countryTags: countryTags)?.owner;
    for (final String key in best.keys.where((String k) => !k.contains(' ')).toList()) {
      final String? mine = ownerOf(key);
      for (final String longer in db.longerBrandKeys(key)) {
        // The brand first ("Philadelphia Light", "Lion Bar") is a line of
        // that brand, whatever owner the DB gives it; only a brand that ends
        // in the word ("Cœur de Lion") is another one.
        if (longer.startsWith('$key ')) {
          continue;
        }
        final List<String> others = longer.split(' ').where((String w) => w != key && w.length >= 3).toList();
        // A letter off counts ("CEUR" for "CŒUR"): this only ever drops an
        // answer, never adds one.
        bool seen(final String w) => onPack.contains(w) || (w.length >= 5 && onPack.any((String t) => _oneOff(w, t)));
        final bool allSeen = others.isNotEmpty && !others.any(packWords.contains) && others.every(seen);
        // 6/12: the phone's reader did not read "CŒUR" at all, only a small
        // "DE" set into the big "LION": the word before the brand's own,
        // printed right by it, tells it is part of the longer brand.
        final List<String> parts = longer.split(' ');
        final int at = parts.indexOf(key);
        final bool prevNear = at > 0 && _wordNear(lines, words, key, parts[at - 1]);
        if (!allSeen && !prevNear) {
          continue;
        }
        final String? theirs = ownerOf(longer);
        if (theirs != null && OwnershipNorm.normCore(theirs) != OwnershipNorm.normCore(mine ?? '')) {
          best.remove(key);
          break;
        }
      }
    }
    final List<MapEntry<String, (double, String)>> ranked = best.entries.toList()
      ..sort((MapEntry<String, (double, String)> a, MapEntry<String, (double, String)> b) => b.value.$1.compareTo(a.value.$1));
    final List<BrandCandidate> out = <BrandCandidate>[];
    final Set<String> owners = <String>{};
    for (final MapEntry<String, (double, String)> e in ranked) {
      final LocalOwnerResult? owner = db.lookup(barcode: '', brands: e.value.$2, countryTags: countryTags);
      if (owner == null || !owners.add(OwnershipNorm.normCore(owner.owner))) {
        continue;
      }
      out.add(BrandCandidate(key: e.key, name: _displayName(e.key, owner), owner: owner, score: e.value.$1));
      if (out.length >= limit) {
        break;
      }
    }
    return out;
  }

  /// A line that is just [key] has a line ending in [prev] right by it:
  /// over, under or inside its height, within a few letters sideways.
  static bool _wordNear(
    final List<PackTextLine> lines,
    final List<String> Function(PackTextLine) words,
    final String key,
    final String prev,
  ) {
    for (final PackTextLine a in lines) {
      final List<String> wa = words(a);
      if (wa.length != 1 || OwnershipNorm.normCore(wa.single) != key || !a.placed) {
        continue;
      }
      for (final PackTextLine b in lines) {
        if (identical(a, b) || !b.placed) {
          continue;
        }
        final List<String> wb = words(b);
        if (wb.isEmpty || wb.last != prev) {
          continue;
        }
        final double big = math.max(a.height, b.height);
        if ((b.top - a.top).abs() < big * 1.2 && (b.left - a.left).abs() < big * 4) {
          return true;
        }
      }
    }
    return false;
  }

  /// [a] and [b] differ by at most one letter (added, dropped or changed).
  static bool _oneOff(final String a, final String b) {
    if ((a.length - b.length).abs() > 1 || a == b) {
      return a == b;
    }
    int i = 0;
    int j = 0;
    int edits = 0;
    while (i < a.length && j < b.length) {
      if (a[i] == b[j]) {
        i++;
        j++;
        continue;
      }
      if (++edits > 1) {
        return false;
      }
      if (a.length > b.length) {
        i++;
      } else if (b.length > a.length) {
        j++;
      } else {
        i++;
        j++;
      }
    }
    return edits + (a.length - i) + (b.length - j) <= 1;
  }

  /// Whether [b] reads right after [a]: below it or right of it, close,
  /// with letters of about the same size. Without places: read next.
  static bool _nextTo(final PackTextLine a, final PackTextLine b, final int ia, final int ib) {
    final double big = math.max(a.height, b.height);
    if (math.min(a.height, b.height) < big * 0.6) {
      return false;
    }
    if (!a.placed || !b.placed) {
      return ib == ia + 1;
    }
    final double dy = b.top - a.top;
    final double dx = b.left - a.left;
    // Below, starting about where it starts (or centred under it).
    final bool below = dy > big * 0.5 && dy < big * 1.8 && dx.abs() < big * 4;
    // Same row, to the right.
    final bool right = dy.abs() < big * 0.5 && dx > 0 && dx < big * 8;
    return below || right;
  }

  /// The brand as the DB writes it when it has it ("Nutella"), else the
  /// words in title case.
  static String _displayName(final String key, final LocalOwnerResult owner) {
    for (final String n in owner.chain) {
      if (OwnershipNorm.normCore(n) == key) {
        return n;
      }
    }
    if (OwnershipNorm.normCore(owner.owner) == key) {
      return owner.owner;
    }
    return key
        .split(' ')
        .map((String w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1))
        .join(' ');
  }
}
