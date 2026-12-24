import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';
import 'package:workmanager/workmanager.dart';

import 'home_widget_host.dart';
import 'phone_debug.dart';
import 'phone_state.dart';

/// Keeps the widget (and what the app shows first) up to date while the
/// app is closed.
abstract interface class PhoneJob {
  /// Also when it runs already: that one goes on as it is.
  Future<void> start();
  Future<void> stop();
}

/// Of a build or test without a background job.
class NoPhoneJob implements PhoneJob {
  const NoPhoneJob();
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
}

final phoneJobProvider = Provider<PhoneJob>((ref) => const NoPhoneJob());

class WorkmanagerJob implements PhoneJob {
  static const _name = 'usage';

  /// The shortest Android allows; it runs later when the phone is idle.
  static const every = Duration(minutes: 15);

  @override
  Future<void> start() async {
    await Workmanager().initialize(phoneJobMain);
    await Workmanager().registerPeriodicTask(
      _name,
      _name,
      frequency: every,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  @override
  Future<void> stop() => Workmanager().cancelByUniqueName(_name);
}

/// Where Android starts the job, in an engine of its own.
@pragma('vm:entry-point')
void phoneJobMain() => Workmanager().executeTask((_, _) async {
  final client = debugGitHub() ?? http.Client();
  try {
    await runPhoneJob(
      prefs: await SharedPreferences.getInstance(),
      client: client,
      clock: DateTime.now,
      updateWidget: updateHomeWidget,
    );
  } finally {
    client.close();
  }
  // Also when GitHub could not be reached: the next run is soon enough.
  return true;
});

/// Reads the Gist with what the app and earlier runs left (etag, wait,
/// budget) and hands the result to the widget. Unlinked, it asks nothing
/// and only takes from the widget what an unlinking cut short left there.
Future<void> runPhoneJob({
  required SharedPreferences prefs,
  required http.Client client,
  required DateTime Function() clock,
  required HomeWidgetUpdate updateWidget,
}) async {
  await prefs.reload();
  final sync = PhoneSync(
    prefs: prefs,
    reader: GistReader(client: client, clock: clock),
    clock: clock,
  );
  final link = sync.link;
  if (link != null) await sync.refresh(link);
  await updateWidget(sync, PhoneSettings.read(prefs));
}
