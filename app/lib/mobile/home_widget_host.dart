import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:home_widget/home_widget.dart';

import 'phone_state.dart';
import 'phone_widget.dart';

/// Hands the widget what is on disk now and has it drawn again.
typedef HomeWidgetUpdate = Future<void> Function(
  PhoneSync sync,
  PhoneSettings settings,
);

/// Does nothing unless `main_mobile` gives [updateHomeWidget].
final homeWidgetProvider = Provider<HomeWidgetUpdate>((ref) => (_, _) async {});

/// The key `UsageWidget.kt` reads.
const homeWidgetModelKey = 'model';

Future<void> updateHomeWidget(PhoneSync sync, PhoneSettings settings) async {
  final link = sync.link;
  final model = homeWidgetModel(
    link == null ? null : sync.content(link),
    period: settings.widgetPeriod,
    showRemaining: settings.showRemaining,
  );
  await HomeWidget.saveWidgetData<String>(
    homeWidgetModelKey,
    jsonEncode(model),
  );
  await HomeWidget.updateWidget(
    qualifiedAndroidName: 'io.github.lumero.tokmori.UsageWidget',
  );
}
