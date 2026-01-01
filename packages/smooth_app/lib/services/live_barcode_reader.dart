import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart' show CameraImage, ImageFormatGroup, Plane;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:image/image.dart' as img;
import 'package:smooth_app/helpers/gs1_code.dart';
import 'package:smooth_app/services/zxing_barcode_reader.dart';

/// 25/11 2026: barcodes read from the live camera picture, before the
/// shutter is pressed, as every barcode app does. One photo gives the
/// readers one chance; the live picture gives them several a second while
/// the hand moves, the focus settles and the glare shifts.
///
/// 9/12: each frame's grey (Y) pixels are read in a background isolate in
/// one of four ways, taking turns: the whole frame made 3, 2 or 4 times
/// smaller (a big or soft barcode reads better small, and it is quick),
/// or the middle three quarters at full size (a small, far one). On the
/// 240 test photos with a barcode that read 223 within 2-3 frames and
/// none wrong; the middle at full size alone (until 8/12) read 124.
///
/// A code counts once it was read in two of the last [keep] frames and
/// in two frames more than any other code ([agreed]). Single frames
/// misread often (a UPC "0118702996153" read inside "5740700996153"), and
/// the same misread can repeat on a still picture.
class LiveBarcodeReader {
  LiveBarcodeReader({required this.onCode, this.window = const Duration(seconds: 2), this.keep = 8});

  /// Called once per [start] with the product code.
  final void Function(String code) onCode;
  final Duration window;
  final int keep;

  static const int _formats = Format.ean13 | Format.ean8 | Format.upca | Format.upce;

  bool _running = false;
  bool _busy = false;
  bool _done = false;
  final List<(DateTime, Set<(String, String)>)> _frames = <(DateTime, Set<(String, String)>)>[];

  /// Frames read since [start], for the log.
  int frames = 0;
  int _ms = 0;

  /// The milliseconds of the last 30 frames, for the log: shows when the
  /// phone gets hot and slows down, which the average since [start] hides.
  int _recentMs = 0;

  /// 7/12: no frame is read before this. After each frame the reader rests
  /// as long as it worked (and at least [minGap]), so it is busy at most
  /// half the time. Read back to back, the frames kept the phone hot.
  DateTime _nextAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration minGap = Duration(milliseconds: 100);

  Future<void> start() async {
    _done = false;
    _frames.clear();
    frames = 0;
    _ms = 0;
    _recentMs = 0;
    _nextAt = DateTime.fromMillisecondsSinceEpoch(0);
    _running = true;
  }

  void stop() {
    _running = false;
  }

  /// For the camera's image stream; frames that come while one is being
  /// read are skipped.
  Future<void> onFrame(final CameraImage image) async {
    if (!_running || _busy || _done || DateTime.now().isBefore(_nextAt)) {
      return;
    }
    final ImageFormatGroup group = image.format.group;
    if (group != ImageFormatGroup.yuv420 && group != ImageFormatGroup.nv21) {
      return;
    }
    _busy = true;
    final Stopwatch watch = Stopwatch()..start();
    try {
      final Plane plane = image.planes.first;
      final Uint8List y = plane.bytes;
      final int width = image.width;
      final int height = image.height;
      final int stride = plane.bytesPerRow;
      final int way = frames % ways;
      final bool vision = _vision;
      final (List<String>, Lum?) read = await readInIsolate(y, width, height, stride, way, vision);
      final List<(String, String)> texts = <(String, String)>[for (final String t in read.$1) ('z$way', t)];
      final Lum? small = read.$2;
      if (small != null) {
        texts.addAll(<(String, String)>[for (final String t in await _visionCodes(small)) ('v${_visionWay(way)}', t)]);
      }
      frames++;
      _ms += watch.elapsedMilliseconds;
      _recentMs += watch.elapsedMilliseconds;
      if (frames == 1 || frames % 30 == 0) {
        // For the device log: proof the live picture is being read, and how fast.
        final int recent = frames == 1 ? _recentMs : _recentMs ~/ 30;
        debugPrint('OWNED_LIVE frames=$frames avgMs=${_ms ~/ frames} recentMs=$recent size=${width}x$height read=${texts.length}');
        _recentMs = 0;
      }
      final String? code = vote(texts, DateTime.now());
      if (code != null && !_done && _running) {
        _done = true;
        debugPrint('OWNED_LIVE code=$code frames=$frames');
        onCode(code);
      }
    } catch (_) {
      // A frame that could not be read; the next one is.
    } finally {
      final Duration worked = watch.elapsed;
      _nextAt = DateTime.now().add(worked > minGap ? worked : minGap);
      _busy = false;
    }
  }

  /// How many ways a frame is read, taking turns ([frameLum]).
  static const int ways = 4;

  /// The grey pixels to read for [way]: 0, 1, 2 = the whole frame 3, 2, 4
  /// times smaller (each pixel the average of a block); 3 = the middle
  /// three quarters at full size. [y] has [stride] bytes a row.
  static Lum frameLum(final Uint8List y, final int width, final int height, final int stride, final int way) {
    if (way == 3) {
      final int w = (width * 0.75).round();
      final int h = (height * 0.75).round();
      final int x0 = (width - w) ~/ 2;
      final int y0 = (height - h) ~/ 2;
      final Uint8List out = Uint8List(w * h);
      for (int r = 0; r < h; r++) {
        final int from = (y0 + r) * stride + x0;
        out.setRange(r * w, r * w + w, y, from);
      }
      return Lum(out, w, h);
    }
    final int k = const <int>[3, 2, 4][way];
    final int w = width ~/ k;
    final int h = height ~/ k;
    final Uint8List out = Uint8List(w * h);
    final Uint32List sums = Uint32List(w);
    final int n = k * k;
    for (int r = 0; r < h; r++) {
      sums.fillRange(0, w, 0);
      for (int dy = 0; dy < k; dy++) {
        final int row = (r * k + dy) * stride;
        for (int x = 0, i = row; x < w; x++) {
          int s = 0;
          for (int dx = 0; dx < k; dx++) {
            s += y[i++];
          }
          sums[x] += s;
        }
      }
      final int o = r * w;
      for (int x = 0; x < w; x++) {
        out[o + x] = sums[x] ~/ n;
      }
    }
    return Lum(out, w, h);
  }

  /// 9/12: Apple Vision (iOS) reads every frame too, made 2 times smaller.
  /// On the test photos it read 217 of 240 alone and zxing-cpp 223; the
  /// two together 232, none wrong. Off where the channel is missing.
  static const MethodChannel _channel = MethodChannel('owned/vision');
  bool _vision = Platform.isIOS;

  Future<List<String>> _visionCodes(final Lum lum) async {
    try {
      final List<Object?>? codes = await _channel.invokeListMethod<Object?>('barcodes', <String, Object>{
        'bytes': lum.pixels,
        'width': lum.width,
        'height': lum.height,
      });
      return <String>[for (final Object? c in codes ?? const <Object?>[]) if (c is String) c];
    } on MissingPluginException {
      _vision = false;
    } catch (_) {}
    return const <String>[];
  }

  /// Which of the smaller pictures Apple Vision reads for [way]: the same
  /// as zxing-cpp's, but the 2 times smaller one for the full-size middle.
  static int _visionWay(final int way) => way == 3 ? 1 : way;

  /// The barcodes zxing-cpp reads in one frame, in the isolate, and with
  /// [forVision] the picture for Apple Vision ([_visionWay]).
  static (List<String>, Lum?) readFrame(
    final Uint8List y,
    final int width,
    final int height,
    final int stride,
    final int way, {
    final bool forVision = false,
  }) {
    final Lum lum = frameLum(y, width, height, stride, way);
    final Lum? small = forVision ? (way == 3 ? frameLum(y, width, height, stride, 1) : lum) : null;
    final Codes result = zx.readBarcodes(
      lum.pixels,
      DecodeParams(
        imageFormat: ImageFormat.lum,
        format: _formats,
        width: lum.width,
        height: lum.height,
        tryHarder: true,
        tryRotate: true,
        tryInverted: false,
        tryDownscale: true,
        maxNumberOfSymbols: 3,
        isMultiScan: true,
        maxSize: math.max(lum.width, lum.height),
      ),
    );
    return (
      <String>[
        for (final Code c in result.codes)
          if (c.isValid && c.text != null) c.text!,
      ],
      small,
    );
  }

  /// For the self-test (9/12): a still picture read the way the camera's
  /// frames are, frame after frame (150 ms apart, the four ways in turn,
  /// Apple Vision too), until a code counts. The code and the frames used.
  Future<(String?, int)> readStill(final Lum frame, {final int maxFrames = 12, final bool logReads = false}) async {
    await start();
    final DateTime t0 = DateTime(2026);
    for (int i = 0; i < maxFrames; i++) {
      final int way = i % ways;
      final bool vision = _vision;
      final Uint8List y = frame.pixels;
      final int w = frame.width;
      final int h = frame.height;
      final (List<String>, Lum?) read = await readInIsolate(y, w, h, w, way, vision);
      final List<(String, String)> texts = <(String, String)>[for (final String t in read.$1) ('z$way', t)];
      if (read.$2 != null) {
        texts.addAll(<(String, String)>[for (final String t in await _visionCodes(read.$2!)) ('v${_visionWay(way)}', t)]);
      }
      if (logReads && texts.isNotEmpty) {
        debugPrint('OWNED_LIVEREAD $i ${texts.map(((String, String) r) => '${r.$1}=${r.$2}').join(' ')}');
      }
      final String? code = vote(texts, t0.add(Duration(milliseconds: 150 * i)));
      if (code != null) {
        stop();
        return (code, i + 1);
      }
    }
    stop();
    return (null, maxFrames);
  }

  /// [readFrame] in a new isolate. A plain (not async) function on purpose:
  /// a closure made inside an async method can carry that method's state
  /// (its completer) along, and Isolate.run then refuses it (9/12, phone).
  static Future<(List<String>, Lum?)> readInIsolate(
    final Uint8List y,
    final int width,
    final int height,
    final int stride,
    final int way,
    final bool vision,
  ) =>
      Isolate.run(() => readFrame(y, width, height, stride, way, forVision: vision));

  /// [stillFrame] in a new isolate (see [readInIsolate]).
  static Future<Lum?> stillFrameInIsolate(final Uint8List bytes) => Isolate.run(() => stillFrame(bytes));

  /// A photo ([bytes], JPEG) as a camera frame: grey, upright, about 4000
  /// pixels on the long side like the 12 MP camera's.
  static Lum? stillFrame(final Uint8List bytes) {
    final img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return null;
    }
    Lum lum = Lum.of(img.bakeOrientation(decoded));
    while (math.max(lum.width, lum.height) * 1.05 < ZxingBarcodeReader.maxUp) {
      final Lum bigger = lum.bigger();
      if (identical(bigger, lum)) {
        break;
      }
      lum = bigger;
    }
    return lum.fit(4032);
  }

  /// A right check digit, and not a shop's weighed-food code. EAN-8 codes
  /// starting with 2 do count: Lidl prints its own brands with them.
  static bool _counts(final String code) =>
      Gs1Code.hasValidCheckDigit(code) && !(code.length == 13 && Gs1Code.isInStoreCode(code));

  /// The product code to open, once it was read in two of the last [keep]
  /// frames (within [window]), in two frames more than any other code, and
  /// by two different readers or pictures (sources); null until then.
  /// [reads] are what one frame read: (source, text). Sources are "z0".."z3"
  /// (zxing-cpp, way 0-3) and "v0".."v2" (Apple Vision on picture 0-2).
  ///
  /// 9/12: on the phone two still test photos gave a wrong code twice from
  /// the same reader and picture (a still picture repeats its misread); no
  /// misread was ever made by two different ones.
  String? vote(final List<(String, String)> reads, final DateTime now) {
    _frames.add((
      now,
      <(String, String)>{
        for (final (String, String) r in reads)
          if (Gs1Code.toProductCode(r.$2) case final String p when _counts(p)) (r.$1, p),
      },
    ));
    // 18/12: zxing-cpp and Apple Vision both reading the one code in this
    // frame open it at once. On 480 self-test runs on the phone that gave
    // 203 right (190 in the first frame) and none wrong: every misread came
    // from one reader only. Before, a code always waited for a second frame.
    final Set<(String, String)> current = _frames.last.$2;
    final Set<String> inFrame = <String>{for (final (String, String) r in current) r.$2};
    if (inFrame.length == 1 &&
        current.any(((String, String) r) => r.$1.startsWith('z')) &&
        current.any(((String, String) r) => r.$1.startsWith('v'))) {
      return inFrame.single;
    }
    _frames.removeWhere(((DateTime, Set<(String, String)>) f) => now.difference(f.$1) > window);
    while (_frames.length > keep) {
      _frames.removeAt(0);
    }
    final Map<String, int> seen = <String, int>{};
    final Map<String, Set<String>> from = <String, Set<String>>{};
    for (final (DateTime, Set<(String, String)>) f in _frames) {
      for (final String c in <String>{for (final (String, String) r in f.$2) r.$2}) {
        seen[c] = (seen[c] ?? 0) + 1;
      }
      for (final (String, String) r in f.$2) {
        (from[r.$2] ??= <String>{}).add(r.$1);
      }
    }
    final List<String> ok = agreed(seen).where((String c) => (from[c]?.length ?? 0) >= 2).toList();
    return ok.length == 1 ? ok.single : null;
  }

  /// Codes in two frames, and in two frames more than any other code.
  static List<String> agreed(final Map<String, int> seen) => <String>[
    for (final MapEntry<String, int> e in seen.entries)
      if (e.value >= 2 &&
          seen.entries.every((final MapEntry<String, int> o) => o.key == e.key || e.value >= o.value + 2))
        e.key,
  ];
}
