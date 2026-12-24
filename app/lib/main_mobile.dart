import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mobile/background_job.dart';
import 'mobile/camera_scanner.dart';
import 'mobile/home_widget_host.dart';
import 'mobile/phone_app.dart';
import 'mobile/phone_debug.dart';
import 'mobile/qr_scanner.dart';
import 'settings.dart' show sharedPrefsProvider;
import 'shared/clock_state.dart';
import 'shared/mori_sprites.dart';

/// The phone app's entry (`flutter build apk -t lib/main_mobile.dart`),
/// apart from the PC's `main.dart` so that no Windows code is reachable
/// from it.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await MoriSprites.load(rootBundle);
  final prefs = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        if (debugGitHub() case final client?)
          httpClientProvider.overrideWithValue(client),
        phoneJobProvider.overrideWithValue(WorkmanagerJob()),
        homeWidgetProvider.overrideWithValue(updateHomeWidget),
        qrScannerProvider.overrideWithValue(const CameraQrScanner()),
      ],
      child: const TokmoriPhoneApp(),
    ),
  );
}
