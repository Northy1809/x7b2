import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smooth_app/helpers/no_tracking.dart';

class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with TraceableClientMixin {
  @override
  String get actionName => 'Opened page';

  @override
  Widget build(BuildContext context) => const Text('page');
}

void main() {
  // 31/12: Matomo's own TraceableClientMixin throws in initState when Matomo
  // was never initialised (Owned never initialises it), and the product page
  // was a grey box in release builds from 8/11.
  testWidgets('a page with the tracking mixin opens without Matomo', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: _Page()));
    expect(tester.takeException(), isNull);
    expect(find.text('page'), findsOneWidget);
  });

  test("no page mixes in Matomo's own TraceableClientMixin", () {
    final List<String> offenders = <String>[
      for (final FileSystemEntity f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart'))
          if (f.readAsStringSync() case final String s)
            if (s.contains('TraceableClientMixin') && s.contains('package:matomo_tracker/')) f.path,
    ];
    expect(offenders, isEmpty);
  });
}
