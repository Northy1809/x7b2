import 'package:flutter/widgets.dart';

/// Owned sends no usage analytics (8/11: Matomo is never initialised).
///
/// Open Food Facts' pages still mixed in Matomo's `TraceableClientMixin`,
/// whose `initState` tracks a page view and throws `MatomoException` when
/// Matomo was not initialised. In a release build that page became a grey
/// box: the product page, opened from a scan, a search or the history, was
/// grey from 8/11 to 31/12.
///
/// This stand-in has the same name and the one member the pages override,
/// and does nothing.
@optionalTypeArgs
mixin TraceableClientMixin<T extends StatefulWidget> on State<T> {
  /// What Matomo would have called the page view. Not sent anywhere.
  @protected
  String get actionName => '';
}
