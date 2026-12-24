import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:home_widget/home_widget.dart';

import 'phone_state.dart';
import 'phone_widget.dart';

/// Hands the widgets what is on disk now and has them drawn again; without a
/// [PhoneSync] (unlinking) they get nothing, whatever is on disk.
typedef HomeWidgetUpdate = Future<void> Function(
  PhoneSync? sync,
  PhoneSettings settings,
);

/// Does nothing unless `main_mobile` gives [updateHomeWidget].
final homeWidgetProvider = Provider<HomeWidgetUpdate>((ref) => (_, _) async {});

/// The key `UsageWidget.kt` reads.
const homeWidgetModelKey = 'model';

/// The widgets there are, by their classes in `UsageWidget.kt` and
/// `LockUsageWidget.kt`.
const homeWidgets = [
  'UsageWidget',
  'SmallUsageWidget',
  'LockUsageWidget',
  'LockRingWidget',
];

Future<void> updateHomeWidget(PhoneSync? sync, PhoneSettings settings) async {
  // The other engine may have changed the link since.
  await sync?.prefs.reload();
  final link = sync?.link;
  final model = homeWidgetModel(
    link,
    link == null ? const PhoneContent() : sync!.content(link),
    period: settings.widgetPeriod,
    showRemaining: settings.showRemaining,
  );
  try {
    final saved = await HomeWidget.saveWidgetData<String>(
      homeWidgetModelKey,
      jsonEncode(model),
    );
    if (saved != true) debugPrint('phone: the widget model was not saved');
  } on PlatformException catch (e) {
    debugPrint('phone: the widget model was not saved (${e.code})');
  }
  // Also with the model of before: the widget reads the link and whether
  // the lock screen hides the usage from the app's own preferences.
  try {
    for (final widget in homeWidgets) {
      await HomeWidget.updateWidget(
        qualifiedAndroidName: 'io.github.lumero.tokmori.$widget',
      );
    }
  } on PlatformException catch (e) {
    debugPrint('phone: the widget was not updated (${e.code})');
  }
}
