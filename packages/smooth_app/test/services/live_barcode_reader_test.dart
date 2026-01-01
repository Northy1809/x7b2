import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:smooth_app/services/live_barcode_reader.dart';
import 'package:smooth_app/services/zxing_barcode_reader.dart';

/// 25/11: a live barcode opens only when frames agree. 9/12: two of the
/// last frames, and two more than any other code.
void main() {
  final DateTime t0 = DateTime(2026, 11, 25, 12);
  LiveBarcodeReader reader() => LiveBarcodeReader(onCode: (_) {});

  // Each frame read by zxing-cpp in the next way, as the camera does.
  final Map<LiveBarcodeReader, int> ways = <LiveBarcodeReader, int>{};
  String? v(final LiveBarcodeReader r, final List<String> codes, final DateTime t) {
    final int way = ways[r] = ((ways[r] ?? -1) + 1) % LiveBarcodeReader.ways;
    return r.vote(<(String, String)>[for (final String c in codes) ('z$way', c)], t);
  }

  test('two frames reading the same code open it', () {
    final LiveBarcodeReader r = reader();
    expect(v(r, <String>['3017620422003'], t0), isNull);
    expect(v(r, <String>['3017620422003'], t0.add(const Duration(milliseconds: 300))), '3017620422003');
  });

  test('a misread in one frame does not open anything; the code must lead by two frames', () {
    final LiveBarcodeReader r = reader();
    expect(v(r, <String>['3017620422003'], t0), isNull);
    expect(v(r, <String>['5000112637922'], t0.add(const Duration(milliseconds: 200))), isNull);
    expect(v(r, <String>['5000112637922'], t0.add(const Duration(milliseconds: 400))), isNull);
    expect(v(r, <String>['5000112637922'], t0.add(const Duration(milliseconds: 600))), '5000112637922');
  });

  test('a misread repeated as often as the right code opens nothing (9/12)', () {
    final LiveBarcodeReader r = reader();
    for (int i = 0; i < 6; i++) {
      final DateTime t = t0.add(Duration(milliseconds: 200 * i));
      expect(v(r, <String>[if (i.isEven) '5740700996153' else '0118702996153'], t), isNull);
    }
  });

  test('the same reader and picture misreading again opens nothing; another one confirms (9/12)', () {
    final LiveBarcodeReader r = reader();
    for (int i = 0; i < 6; i++) {
      expect(r.vote(<(String, String)>[('z1', '0130640000006')], t0.add(Duration(milliseconds: 150 * i))), isNull);
    }
    final LiveBarcodeReader q = reader();
    expect(q.vote(<(String, String)>[('z1', '3017620422003')], t0), isNull);
    expect(q.vote(<(String, String)>[('v1', '3017620422003')], t0.add(const Duration(milliseconds: 150))), '3017620422003');
  });

  test('zxing-cpp and Apple Vision agreeing in one frame open it at once (18/12)', () {
    final LiveBarcodeReader r = reader();
    expect(r.vote(<(String, String)>[('z1', '3017620422003'), ('v1', '3017620422003')], t0), '3017620422003');
  });

  test('one frame with two readers but two codes waits (18/12)', () {
    final LiveBarcodeReader r = reader();
    expect(r.vote(<(String, String)>[('z1', '3017620422003'), ('v1', '3017620422003'), ('z1', '5000112637922')], t0),
        isNull);
    final LiveBarcodeReader q = reader();
    expect(q.vote(<(String, String)>[('z1', '3017620422003'), ('z3', '3017620422003')], t0), isNull);
  });

  test('frames are read four ways: 3, 2, 4 times smaller and the middle', () {
    // 12 x 8 frame with 2 padding bytes a row; pixel = x + 10 * y.
    const int w = 12, h = 8, stride = 14;
    final Uint8List y = Uint8List(stride * h);
    for (int r = 0; r < h; r++) {
      for (int x = 0; x < w; x++) {
        y[r * stride + x] = x + 10 * r;
      }
    }
    final Lum a = LiveBarcodeReader.frameLum(y, w, h, stride, 0);
    expect(<int>[a.width, a.height], <int>[4, 2]);
    expect(a.pixels.first, 11); // mean of x 0..2, rows 0..2
    final Lum b = LiveBarcodeReader.frameLum(y, w, h, stride, 1);
    expect(<int>[b.width, b.height], <int>[6, 4]);
    expect(b.pixels[1], 7); // x 2..3, rows 0..1: (2+3+12+13)/4
    final Lum c = LiveBarcodeReader.frameLum(y, w, h, stride, 2);
    expect(<int>[c.width, c.height], <int>[3, 2]);
    final Lum d = LiveBarcodeReader.frameLum(y, w, h, stride, 3);
    expect(<int>[d.width, d.height], <int>[9, 6]);
    expect(d.pixels.first, 1 + 10 * 1);
  });

  test('frames too far apart start over', () {
    final LiveBarcodeReader r = reader();
    expect(v(r, <String>['3017620422003'], t0), isNull);
    expect(v(r, <String>['3017620422003'], t0.add(const Duration(seconds: 3))), isNull);
  });

  test('a wrong check digit, a shop code or two products in view wait', () {
    final LiveBarcodeReader r = reader();
    for (int i = 0; i < 3; i++) {
      final DateTime t = t0.add(Duration(milliseconds: 200 * i));
      expect(v(r, <String>['3017620422004'], t), isNull);
      expect(v(r, <String>['2012345678903'], t), isNull);
      expect(v(r, <String>['3017620422003', '5000112637922'], t), isNull);
    }
  });

  test('Lidl EAN-8 codes starting with 2 count', () {
    final LiveBarcodeReader r = reader();
    expect(v(r, <String>['20004101'], t0), isNull);
    expect(v(r, <String>['20004101'], t0.add(const Duration(milliseconds: 200))), '20004101');
  });

  test('an empty frame between two reads does not reset', () {
    final LiveBarcodeReader r = reader();
    expect(v(r, <String>['3017620422003'], t0), isNull);
    expect(v(r, <String>[], t0.add(const Duration(milliseconds: 150))), isNull);
    expect(v(r, <String>['3017620422003'], t0.add(const Duration(milliseconds: 300))), '3017620422003');
  });

  test('a photo becomes a camera-sized grey frame', () {
    final Uint8List jpg = img.encodeJpg(img.Image(width: 100, height: 75));
    final Lum? f = LiveBarcodeReader.stillFrame(jpg);
    expect(f, isNotNull);
    expect(<int>[f!.width, f.height], <int>[4000, 3000]);
  });
}
